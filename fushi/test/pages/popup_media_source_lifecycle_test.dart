import 'package:drift/native.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/implementations/dictionary_page_mixin.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/fake_inappwebview_platform.dart';
import '../helpers/popup_mining_target_overrides.dart';
import '../helpers/test_platform_services.dart';

class _LifecycleHostAppModel extends AppModel {
  _LifecycleHostAppModel() : super(testPlatformServices()) {
    themeNotifier = _FixedTheme();
  }

  final List<FushiDatabase> reopened = <FushiDatabase>[];

  @override
  Future<void> initialise() async {
    final FushiDatabase nextDb = FushiDatabase.forTesting(
      NativeDatabase.memory(),
    );
    reopened.add(nextDb);
    wireDatabaseForTesting(
      nextDb,
      dictionaryRepository: DictionaryRepository(nextDb),
    );
  }
}

class _FixedTheme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;

  @override
  ThemeData get theme => ThemeData.light();

  @override
  ThemeData get darkTheme => ThemeData.dark();

  @override
  ThemeMode get themeMode => ThemeMode.light;
}

class _PopupHost extends ConsumerStatefulWidget {
  const _PopupHost({super.key});

  @override
  ConsumerState<_PopupHost> createState() => _PopupHostState();
}

class _PopupHostState extends ConsumerState<_PopupHost>
    with DictionaryPageMixin {
  final DictionaryPopupController controller = DictionaryPopupController(
    lowMemory: false,
  );

  @override
  ModuleId? get lookupHostModule => null;

  @override
  void dropLookupPauseMark() {}

  @override
  AppModel get mixinAppModel => ref.read(appProvider);

  @override
  ThemeData get mixinTheme => Theme.of(context);

  void seedWarmSlot() => setState(() => controller.seedWarmSlot());

  void rebuild() => setState(() {});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final Size screen = Size(constraints.maxWidth, constraints.maxHeight);
        return Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            for (int i = 0; i < controller.entries.length; i++)
              buildNestedPopupLayer(
                index: i,
                screen: screen,
                controller: controller,
                onPush:
                    (
                      String text,
                      Rect rect,
                      List<FushiRubySpan> rubySpans,
                      String contextSentence,
                    ) async => 0,
                onPop: (int index) {},
              ),
          ],
        );
      },
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    LocaleSettings.setLocale(AppLocale.en);
    installFakeInAppWebViewPlatform();
  });

  test(
    'startup before database/prefs attach still rejects preference reads',
    () async {
      final FushiDatabase unloadedDb = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(unloadedDb.close);

      expect(MediaSource.hasDatabase, isFalse);
      expect(
        () => ReaderFushiSource.instance.enableSwipeToClose,
        throwsA(isA<InvariantError>()),
      );

      MediaSource.setDatabase(unloadedDb);
      addTearDown(() => MediaSource.clearDatabase(unloadedDb));

      expect(
        () => ReaderFushiSource.instance.enableSwipeToClose,
        throwsA(isA<PrefsNotLoadedError>()),
      );
    },
  );

  testWidgets(
    'closeDatabase keeps mounted popup layer reading real preferences without throwing, then dispose releases them',
    (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final FushiDatabase db = FushiDatabase.forTesting(
          NativeDatabase.memory(),
        );
        addTearDown(db.close);
        final PreferencesRepository prefs = PreferencesRepository(db);
        await tester.runAsync(() async {
          await prefs.loadFromDb();
          await prefs.core.setRaw(
            dbSourcePrefKey(
              ReaderFushiSource.instance.uniqueKey,
              'enable_swipe_to_close',
            ),
            PrefCodec.encode(true),
          );
          await prefs.core.setRaw(
            dbSourcePrefKey(
              ReaderFushiSource.instance.uniqueKey,
              'dismiss_swipe_sensitivity',
            ),
            PrefCodec.encode(0.9),
          );
        });

        final _LifecycleHostAppModel model = _LifecycleHostAppModel()
          ..wireDatabaseForTesting(
            db,
            dictionaryRepository: DictionaryRepository(db),
          )
          ..wirePreferencesForTesting(prefs)
          ..markInitialisedForTesting();
        final ProviderContainer container = ProviderContainer(
          overrides: <Override>[
            appProvider.overrideWith((Ref ref) => model),
            ...popupMiningTargetTestOverrides(),
          ],
        );

        final GlobalKey<_PopupHostState> hostKey = GlobalKey<_PopupHostState>();
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: TranslationProvider(
              child: MaterialApp(
                home: Scaffold(body: _PopupHost(key: hostKey)),
              ),
            ),
          ),
        );
        hostKey.currentState!.seedWarmSlot();
        await tester.pump();

        expect(
          tester
              .widget<DictionaryPopupLayer>(find.byType(DictionaryPopupLayer))
              .enableSwipeToClose,
          isTrue,
        );

        // Simulate shutdown window (window close / lifecycle detach / closeForPopup):
        // closeDatabase() detaches the live DB connection while the UI tree and
        // mounted popup layer remain alive and can rebuild one more frame.
        await tester.runAsync(model.closeDatabase);

        expect(MediaSource.hasDatabase, isFalse);
        expect(
          () => MediaSource.reloadSharedPreferences(),
          throwsA(isA<InvariantError>()),
        );

        hostKey.currentState!.rebuild();
        await tester.pump();
        expect(tester.takeException(), isNull);

        final DictionaryPopupLayer rebuiltLayer = tester
            .widget<DictionaryPopupLayer>(find.byType(DictionaryPopupLayer));
        // On Windows the platform default is false; true proves the real persisted
        // user preference was read from the retained PrefsCore (not a fake default).
        expect(rebuiltLayer.enableSwipeToClose, isTrue);
        expect(rebuiltLayer.enableTouchSwipeToClose, isTrue);
        expect(ReaderFushiSource.instance.dismissSwipeSensitivity, 0.9);

        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
        await tester.pump();

        expect(
          () => ReaderFushiSource.instance.enableSwipeToClose,
          throwsA(isA<InvariantError>()),
        );
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  test(
    'retryInitialise switches to the new unloaded DB instead of serving stale retained prefs',
    () async {
      final FushiDatabase db1 = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db1.close);
      final PreferencesRepository prefs1 = PreferencesRepository(db1);
      await prefs1.loadFromDb();
      await prefs1.core.setRaw(
        dbSourcePrefKey(
          ReaderFushiSource.instance.uniqueKey,
          'enable_swipe_to_close',
        ),
        PrefCodec.encode(true),
      );

      final _LifecycleHostAppModel model = _LifecycleHostAppModel()
        ..wireDatabaseForTesting(
          db1,
          dictionaryRepository: DictionaryRepository(db1),
        )
        ..wirePreferencesForTesting(prefs1)
        ..markInitialisedForTesting();
      addTearDown(model.dispose);

      await model.retryInitialise();
      final FushiDatabase db2 = model.reopened.single;
      addTearDown(db2.close);

      // New generation's DB is attached but its preferences are not loaded yet.
      expect(MediaSource.hasDatabase, isTrue);
      expect(
        () => ReaderFushiSource.instance.enableSwipeToClose,
        throwsA(isA<PrefsNotLoadedError>()),
      );

      final PreferencesRepository prefs2 = PreferencesRepository(db2);
      await prefs2.loadFromDb();
      await prefs2.core.setRaw(
        dbSourcePrefKey(
          ReaderFushiSource.instance.uniqueKey,
          'enable_swipe_to_close',
        ),
        PrefCodec.encode(false),
      );
      model.wirePreferencesForTesting(prefs2);
      expect(ReaderFushiSource.instance.enableSwipeToClose, isFalse);

      await model.closeForPopup();
      expect(MediaSource.hasDatabase, isFalse);
      expect(ReaderFushiSource.instance.enableSwipeToClose, isFalse);
    },
  );

  test(
    'clearDatabase removes retained prefs owned by that DB for test isolation',
    () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final PreferencesRepository prefs = PreferencesRepository(db);
      await prefs.loadFromDb();
      final _LifecycleHostAppModel model = _LifecycleHostAppModel()
        ..wireDatabaseForTesting(
          db,
          dictionaryRepository: DictionaryRepository(db),
        )
        ..wirePreferencesForTesting(prefs);

      expect(MediaSource.hasDatabase, isTrue);
      MediaSource.clearDatabase(db);
      expect(MediaSource.hasDatabase, isFalse);
      expect(
        () => ReaderFushiSource.instance.enableSwipeToClose,
        throwsA(isA<InvariantError>()),
      );

      model.dispose();
    },
  );
}
