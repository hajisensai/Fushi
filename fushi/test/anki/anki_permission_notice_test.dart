// ignore_for_file: invalid_use_of_protected_member
import 'dart:async';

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

  group('AnkiViewModel errorCode & stale fetch protection', () {
    test(
      'propagates errorCode on failure, replaces on new error, clears on success',
      () async {
        final _ControllableAnkiRepo repo = _ControllableAnkiRepo()
          ..nextResult = const AnkiFetchResult.error(
            'denied',
            code: AnkiErrorCode.permissionPermanentlyDenied,
          );
        final AnkiViewModel vm = AnkiViewModel(repo);
        await Future<void>.delayed(Duration.zero);

        final bool ok1 = await vm.fetchConfiguration();
        expect(ok1, isFalse);
        expect(vm.state.errorCode, AnkiErrorCode.permissionPermanentlyDenied);
        expect(vm.state.hasPermissionSettingsAction, isTrue);

        // Subsequent non-permission error must NOT inherit stale permission code.
        repo.nextResult = const AnkiFetchResult.error(
          'collection is not available',
          code: AnkiErrorCode.collectionUnavailable,
        );
        await vm.fetchConfiguration();
        expect(vm.state.errorCode, AnkiErrorCode.collectionUnavailable);
        expect(vm.state.hasPermissionSettingsAction, isFalse);

        // Unclassified error clears errorCode to null as well.
        repo.nextResult = const AnkiFetchResult.error('raw error');
        await vm.fetchConfiguration();
        expect(vm.state.errorMessage, 'raw error');
        expect(vm.state.errorCode, isNull);
        expect(vm.state.hasPermissionSettingsAction, isFalse);

        // Success clears both errorMessage and errorCode.
        repo.nextResult = const AnkiFetchResult.success(
          decks: <AnkiDeck>[AnkiDeck(id: 1, name: 'Mining')],
          noteTypes: <AnkiNoteType>[
            AnkiNoteType(id: 2, name: 'Basic', fields: <String>['Front']),
          ],
        );
        final bool ok2 = await vm.fetchConfiguration();
        expect(ok2, isTrue);
        expect(vm.state.errorMessage, isNull);
        expect(vm.state.errorCode, isNull);
      },
    );

    test('late stale fetch cannot overwrite a newer fetch result', () async {
      final Completer<AnkiFetchResult> slow = Completer<AnkiFetchResult>();
      final _ControllableAnkiRepo repo = _ControllableAnkiRepo()
        ..pendingFetch = slow;
      final AnkiViewModel vm = AnkiViewModel(repo);
      await Future<void>.delayed(Duration.zero);

      final Future<bool> first = vm.fetchConfiguration();
      // Newer fetch completes immediately with success.
      final bool secondOk = await vm.fetchConfiguration();
      expect(secondOk, isTrue);
      expect(vm.state.errorMessage, isNull);

      // Earlier slow fetch now resolves with permanent denial — must be dropped.
      slow.complete(
        const AnkiFetchResult.error(
          'old denial',
          code: AnkiErrorCode.permissionPermanentlyDenied,
        ),
      );
      expect(await first, isFalse);
      expect(vm.state.errorMessage, isNull);
      expect(vm.state.errorCode, isNull);
    });

    test(
      'stale createLapisSetup superseded by newer fetch stops before createDeck or updateSettings',
      () async {
        final Completer<bool> slowModel = Completer<bool>();
        final _ControllableAnkiRepo repo = _ControllableAnkiRepo()
          ..pendingCreateNoteType = slowModel;
        final AnkiViewModel vm = AnkiViewModel(repo);
        await Future<void>.delayed(Duration.zero);

        final Future<LapisSetupResult> lapis = vm.createLapisSetup();
        final bool newerFetchOk = await vm.fetchConfiguration();
        expect(newerFetchOk, isTrue);

        final int savesBefore = repo.saveSettingsCalls;
        slowModel.complete(true);
        final LapisSetupResult res = await lapis;
        expect(res.outcome, LapisSetupOutcome.failed);
        expect(repo.createDeckCalls, 0);
        expect(repo.saveSettingsCalls, savesBefore);
      },
    );
  });

  group('AnkiSectionRow.notice permission recovery action', () {
    Widget buildHarness(AnkiViewModel vm, AnkiSectionRow row) {
      final _TestAppModel app = _TestAppModel(host);
      return ProviderScope(
        overrides: <Override>[
          appProvider.overrideWith((Ref ref) => app),
          platformServicesProvider.overrideWithValue(testPlatformServices()),
          ankiViewModelProvider.overrideWith((Ref ref) => vm),
        ],
        child: TranslationProvider(
          child: MaterialApp(
            home: Scaffold(
              body: ListView(children: <Widget>[AnkiSettingsBody(row: row)]),
            ),
          ),
        ),
      );
    }

    testWidgets(
      'shows Open settings button on permission errors, invokes channel, and hides after refresh succeeds',
      (WidgetTester tester) async {
        final List<String> channelCalls = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(FushiChannels.anki, (
              MethodCall call,
            ) async {
              channelCalls.add(call.method);
              if (call.method == 'openAnkiPermissionSettings') return true;
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(FushiChannels.anki, null);
        });

        final _ControllableAnkiRepo repo = _ControllableAnkiRepo()
          ..nextResult = const AnkiFetchResult.error(
            'perm denied',
            code: AnkiErrorCode.permissionPermanentlyDenied,
          );
        final AnkiViewModel vm = AnkiViewModel(repo);
        await tester.pumpWidget(buildHarness(vm, AnkiSectionRow.notice));
        await tester.pumpAndSettle();

        // Trigger permanently denied error.
        await vm.fetchConfiguration();
        await tester.pumpAndSettle();

        final Finder openBtn = find.byKey(
          const ValueKey<String>('anki-connection-open-settings'),
        );
        expect(openBtn, findsOneWidget);
        expect(find.text(t.anki_action_open_settings), findsOneWidget);

        await tester.tap(openBtn);
        await tester.pumpAndSettle();
        expect(channelCalls, contains('openAnkiPermissionSettings'));

        // Ordinary permission denial also exposes recovery action.
        repo.nextResult = const AnkiFetchResult.error(
          'denied once',
          code: AnkiErrorCode.permissionDenied,
        );
        await vm.fetchConfiguration();
        await tester.pumpAndSettle();
        expect(openBtn, findsOneWidget);

        // Non-permission error hides the settings action.
        repo.nextResult = const AnkiFetchResult.error(
          'collection unavailable',
          code: AnkiErrorCode.collectionUnavailable,
        );
        await vm.fetchConfiguration();
        await tester.pumpAndSettle();
        expect(openBtn, findsNothing);

        // Successful refresh clears the error and action.
        repo.nextResult = const AnkiFetchResult.success(
          decks: <AnkiDeck>[AnkiDeck(id: 1, name: 'Mining')],
          noteTypes: <AnkiNoteType>[
            AnkiNoteType(id: 2, name: 'Basic', fields: <String>['Front']),
          ],
        );
        await vm.fetchConfiguration();
        await tester.pumpAndSettle();
        expect(openBtn, findsNothing);
      },
    );

    testWidgets(
      'failed refresh does not pop the Create Lapis suggestion dialog',
      (WidgetTester tester) async {
        // Stale decks/noteTypes exist with empty mappings (canMineCards == false),
        // but this refresh fails with permission error.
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
        await tester.pumpWidget(buildHarness(vm, AnkiSectionRow.fetch));
        await tester.pumpAndSettle();

        await tester.tap(find.text(t.anki_fetch));
        await tester.pumpAndSettle();

        expect(find.text(t.anki_lapis_suggest_title), findsNothing);
      },
    );

    testWidgets(
      'showLapisSetupResult attaches Open settings action for both permissionDenied and permissionPermanentlyDenied',
      (WidgetTester tester) async {
        for (final String code in <String>[
          AnkiErrorCode.permissionDenied,
          AnkiErrorCode.permissionPermanentlyDenied,
        ]) {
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
          showLapisSetupResult(
            messengerKey.currentState!,
            LapisSetupResult(LapisSetupOutcome.failed, 'denied', code),
          );
          await tester.pumpAndSettle();
          expect(
            find.text(t.anki_action_open_settings),
            findsOneWidget,
            reason: 'code=$code must offer Open settings action',
          );
        }
      },
    );
  });
}
