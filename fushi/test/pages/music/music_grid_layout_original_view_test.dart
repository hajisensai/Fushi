import 'dart:async';
import 'dart:io';

import 'package:fushi/src/models/music_host.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_session.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/music/music_collection_view.dart';
import 'package:fushi/src/pages/implementations/music/music_track_list.dart';
import 'package:fushi/src/pages/implementations/music/music_track_row_surface.dart'
    show MusicTrackRowSurface;
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/test_music_host.dart';
import '../../helpers/test_platform_services.dart';

/// 音乐模块的集合视图只有两种画法（反馈 Tj28bZywxp）：有网格卡的视图按样式记忆排
/// 封面网格或单列行，没有网格卡的（曲目 / 艺人 / 本地歌单）恒排单列行。

MusicTrackRow _track(String uid) => MusicTrackRow(
  trackUid: uid,
  path: rootRegistry.toStored('/music/$uid.flac'),
  title: 'Title $uid',
  isLossless: true,
  hasEmbeddedCover: false,
  fileMtimeAt: 1,
  fileSize: 1,
  addedAt: 1,
);

class _Backend implements MusicOutputBackend {
  final StreamController<MusicBackendEvent> controller =
      StreamController<MusicBackendEvent>.broadcast(sync: true);

  @override
  Stream<MusicBackendEvent> get events => controller.stream;

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _AppModel extends AppModel {
  _AppModel({
    required this.db,
    required PreferencesRepository prefs,
    required Directory dir,
  }) : super(testPlatformServices()) {
    wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: dir);
    wireDatabaseForTesting(db);
  }

  final FushiDatabase db;

  late final MusicSession _session = MusicSession(
    engine: MusicPlayerEngine(backendFactory: _Backend.new),
    audio: audioCtrl,
    hasSystemMediaSession: platformServices.hasSystemMediaSession,
    audiobook: audiobookHost.audiobookSession,
    database: () => db,
    showMediaNotification: () => false,
  );

  @override
  MusicHost createMusicHost() => TestMusicHost(this, session: () => _session);
}

Widget _app(Widget home) => TranslationProvider(
  child: MaterialApp(
    builder: (BuildContext context, Widget? child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: true),
      child: child!,
    ),
    home: Scaffold(body: home),
  ),
);

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  group('MusicStyledCollection 共用层', () {
    Widget collection({
      bool withGridCards = false,
      MusicViewStyle style = MusicViewStyle.blocks,
    }) => MusicStyledCollection(
      style: style,
      itemCount: 3,
      rowBuilder: (BuildContext context, int i) =>
          SizedBox(key: ValueKey<String>('row-$i'), height: 40),
      gridCardBuilder: withGridCards
          ? (BuildContext context, int i) =>
                SizedBox(key: ValueKey<String>('card-$i'), height: 40)
          : null,
      gridDelegate: withGridCards
          ? (BuildContext context, double width) =>
                const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                )
          : null,
    );

    testWidgets('没有网格卡：恒排单列行', (WidgetTester tester) async {
      await tester.pumpWidget(_app(collection()));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('row-0')), findsOneWidget);
    });

    testWidgets('有网格卡、网格样式：排网格卡', (WidgetTester tester) async {
      await tester.pumpWidget(_app(collection(withGridCards: true)));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('card-0')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('row-0')), findsNothing);
    });

    testWidgets('有网格卡、列表样式：排单列行', (WidgetTester tester) async {
      await tester.pumpWidget(
        _app(collection(withGridCards: true, style: MusicViewStyle.list)),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('row-0')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('card-0')), findsNothing);
    });
  });

  group('MusicTrackList（歌单详情的曲目区）', () {
    late FushiDatabase db;
    late Directory dir;
    late ProviderContainer container;

    setUp(() async {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      dir = Directory.systemTemp.createTempSync('fushi_track_list_grid_');
      final PreferencesRepository prefs = PreferencesRepository(db);
      await prefs.loadFromDb();
      final _AppModel app = _AppModel(db: db, prefs: prefs, dir: dir);
      container = ProviderContainer(
        overrides: <Override>[appProvider.overrideWith((Ref ref) => app)],
      );
    });

    tearDown(() async {
      container.dispose();
      await db.close();
      dir.deleteSync(recursive: true);
    });

    Future<void> pump(WidgetTester tester) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _app(
            MusicTrackList(
              tracks: <MusicTrackRow>[_track('a'), _track('b')],
              albums: const <String, MusicAlbumRow>{},
              context: MusicQueueContext.mixed,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('曲目恒是单列曲目行', (WidgetTester tester) async {
      await pump(tester);
      expect(find.byType(MusicTrackRowSurface), findsNWidgets(2));
    });
  });
}
