// 拍板台 GOQq6K6NOE 的界面：一次问完、记住选择；后台只提醒不弹窗。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/music/music_adopt_offers.dart';
import 'package:fushi/src/media/music/music_adopt_prompt.dart';
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/updates/update_notifier.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  late FushiDatabase db;
  late PreferencesRepository repo;
  late MusicPreferences prefs;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = PreferencesRepository(db);
    await repo.loadFromDb();
    prefs = MusicPreferences(repo);
  });
  tearDown(() async {
    repo.dispose();
    await db.close();
  });

  void find2() => MusicAdoptOffers.of(db).report(7, const <MusicAdoptOffer>[
    MusicAdoptOffer(
      ownerSourceId: 7,
      ownerLabel: 'Anime',
      rootPath: '/a/OST',
      recursive: true,
      trackCount: 12,
    ),
    MusicAdoptOffer(
      ownerSourceId: 7,
      ownerLabel: 'Anime',
      rootPath: '/a/Drama CD',
      recursive: true,
      trackCount: 3,
    ),
  ], complete: true);

  Future<BuildContext> host(WidgetTester tester) async {
    late BuildContext inner;
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) {
                inner = context;
                return const SizedBox.expand();
              },
            ),
          ),
        ),
      ),
    );
    return inner;
  }

  testWidgets('one dialog lists every folder; "always" + skip is remembered', (
    WidgetTester tester,
  ) async {
    final BuildContext context = await host(tester);
    find2();
    final Future<void> asked = askMusicAdoptOffers(context, db, prefs);
    await tester.pumpAndSettle();
    expect(find.text('OST'), findsOneWidget);
    expect(find.text('Drama CD'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('music-adopt-remember')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('music-adopt-skip')));
    await tester.pumpAndSettle();
    await tester.runAsync(() => asked);
    expect(prefs.musicAdoptMode, MusicAdoptMode.never);
    expect(MusicAdoptOffers.of(db).isEmpty, isTrue);
  });

  testWidgets('a background find shows a notice, not a dialog', (
    WidgetTester tester,
  ) async {
    final BuildContext context = await host(tester);
    final RecordingUpdateNotifier system = RecordingUpdateNotifier();
    AppLifecycleState state = AppLifecycleState.resumed;
    final MusicAdoptNotices notices = MusicAdoptNotices(
      context: () => context,
      notifier: () => system,
      lifecycle: () => state,
    )..watch(db, prefs);
    addTearDown(notices.dispose);

    find2();
    await tester.pumpAndSettle();
    expect(find.byType(MusicAdoptDialog), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('music-adopt-notice')),
      findsOneWidget,
    );
    expect(system.sent, isEmpty);
    await tester.tap(find.text(t.music_adopt_review));
    await tester.pumpAndSettle();
    expect(find.byType(MusicAdoptDialog), findsOneWidget);
    Navigator.of(tester.element(find.byType(MusicAdoptDialog))).pop();
    await tester.pumpAndSettle();
    // 关掉 = 先不决定。
    expect(MusicAdoptOffers.of(db).pending, hasLength(2));

    MusicAdoptOffers.of(db).settle(MusicAdoptOffers.of(db).pending);
    state = AppLifecycleState.paused;
    find2();
    await tester.pump();
    await tester.pump();
    expect(system.sent.single.payload, kMusicAdoptNotificationPayload);
  });

  testWidgets('the import page row appears only while something waits', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Scaffold(
            body: MusicAdoptPendingRow(db: db, prefs: prefs),
          ),
        ),
      ),
    );
    final Finder row = find.byKey(
      const ValueKey<String>('music-adopt-pending'),
    );
    expect(row, findsNothing);
    find2();
    await tester.pump();
    expect(row, findsOneWidget);
  });
}
