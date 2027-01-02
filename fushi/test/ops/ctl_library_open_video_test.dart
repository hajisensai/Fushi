import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/ops/ctl_library_routes.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import '../helpers/fake_anki_repository.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/pump_real_until.dart';

class _CtlOpenAppModel extends AppModel {
  _CtlOpenAppModel(PlatformServices platformServices, this._db)
    : super(platformServices) {
    themeNotifier = _CtlOpenAppModelTheme();
  }

  final FushiDatabase _db;

  @override
  FushiDatabase get database => _db;
}

/// [_CtlOpenAppModel] 覆写的 [ThemeNotifier] 成员。
class _CtlOpenAppModelTheme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late FushiDatabase db;
  late PreferencesRepository prefs;
  late Directory storeDir;
  late PlatformServices platformServices;
  late FakeAnkiRepository ankiRepository;
  late AppModel appModel;

  setUpAll(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => Directory.systemTemp.path,
    );
  });

  tearDownAll(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
  });

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    storeDir = Directory.systemTemp.createTempSync('fushi_ctl_open');
    platformServices = testPlatformServices();
    ankiRepository = FakeAnkiRepository();
    appModel = _CtlOpenAppModel(platformServices, db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir);
  });

  tearDown(() async {
    await db.close();
    if (storeDir.existsSync()) storeDir.deleteSync(recursive: true);
  });

  Future<void> insertVideoBook({
    required String bookUid,
    required String videoPath,
    String title = 'Missing Movie',
  }) async {
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value(bookUid),
        title: Value(title),
        videoPath: Value(rootRegistry.toStored(videoPath)),
      ),
    );
  }

  // 2027-01-02：AI 逐集 `library open` 核对字幕，三十多个播放页叠在一起，退出 app 时
  // 每一页都把自己记成「刚看过」。文件缺失的条目同样走完整的开页 / 收页路径，不碰 libmpv。
  testWidgets('library open 连开几集：只留最后一页，且标成程序打开', (WidgetTester tester) async {
    for (final String id in <String>['a', 'b', 'c']) {
      await insertVideoBook(
        bookUid: 'video/$id',
        videoPath: 'D:/does/not/exist/$id.mp4',
      );
    }
    late WidgetRef ref;
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(platformServices),
          ankiRepositoryProvider.overrideWithValue(ankiRepository),
          appProvider.overrideWith((ref) => appModel),
        ],
        child: TranslationProvider(
          child: MaterialApp(
            navigatorKey: appModel.navigatorKey,
            home: Consumer(
              builder: (BuildContext _, WidgetRef r, Widget? _) {
                ref = r;
                return const Scaffold(body: Text('shelf-placeholder'));
              },
            ),
          ),
        ),
      ),
    );
    final CtlRoute open = buildLibraryCtlRoutes(
      OpContext(ref: ref, focusMainWindow: () async {}),
    ).singleWhere((CtlRoute r) => r.pattern.endsWith('/open'));

    for (final String id in <String>['a', 'b', 'c']) {
      bool done = false;
      Object? failure;
      open
          .invoke(
            CtlCall(
              method: 'POST',
              path: open.pattern,
              params: <String, String>{'key': 'video:video/$id'},
            ),
          )
          .then<void>((_) {}, onError: (Object e) => failure = e)
          .whenComplete(() => done = true);
      await pumpRealUntil(
        tester,
        () => done,
        what: 'library open $id returned',
        pumpStep: const Duration(milliseconds: 50),
      );
      expect(failure, isNull);
      await tester.pump(const Duration(seconds: 1));
    }

    final List<VideoFushiPage> pages = tester
        .widgetList<VideoFushiPage>(
          find.byType(VideoFushiPage, skipOffstage: false),
        )
        .toList();
    expect(pages.map((VideoFushiPage p) => p.bookUid), <String>['video/c']);
    expect(pages.single.unattended, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
