import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_history_page.dart';
import 'package:fushi/src/sync/remote_book_client.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/book_stream_overrides.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/shell_layout.dart';
import '../helpers/shortcut_scope.dart';

/// BUG-5827：书配上音频后，书架上那本书的卡变成有声书卡（配对 `srt_books` 行），它的
/// 菜单曾是另一份手抄清单，没有「制作有声书」——有声书工作室从书架上消失了。现在两张
/// 卡由同一张登记表（[BookMenuAction]）派生；这里在真实书架页上点开菜单钉住结果。
void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  setUpAll(() {
    tempDir = Directory.systemTemp.createTempSync('fushi_audiobook_card_menu');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => tempDir.path,
    );
  });
  tearDownAll(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  late FushiDatabase db;
  late PreferencesRepository prefs;
  late AppModel appModel;
  late Directory storeDir;
  late List<MediaItem> epubItems;
  late List<SrtBook> srtBooks;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    storeDir = Directory.systemTemp.createTempSync(
      'fushi_audiobook_card_store',
    );
    appModel = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir);
    appModel.populateLanguages();
    appModel.populateMediaTypes();
    appModel.populateMediaSources();
    epubItems = <MediaItem>[];
    srtBooks = <SrtBook>[];
  });

  tearDown(() async {
    await db.close();
    if (storeDir.existsSync()) {
      try {
        storeDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  Future<void> seedEpub(String bookKey, String title) async {
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: bookKey,
        title: title,
        epubPath: '${tempDir.path}/$bookKey.epub',
        extractDir: StoredPath.external(tempDir.path),
        chapterCount: 1,
        chaptersJson: '["a"]',
        importedAt: 0,
      ),
    );
    epubItems.add(
      MediaItem(
        mediaIdentifier: ReaderFushiSource.mediaIdentifierFor(bookKey),
        title: title,
        mediaTypeIdentifier: ReaderFushiSource.instance.mediaType.uniqueKey,
        mediaSourceIdentifier: ReaderFushiSource.instance.uniqueKey,
        position: 0,
        duration: 1,
        canDelete: false,
        canEdit: true,
      ),
    );
  }

  /// 一张字幕书卡：音频在盘上（不是断链态，菜单里没有断链处置项干扰）。
  SrtBook seedSrt({required String uid, required String bookKey}) {
    final File audio = File('${tempDir.path}/$uid.mp3')
      ..writeAsBytesSync(<int>[1, 2, 3]);
    final SrtBook book = SrtBook()
      ..uid = uid
      ..title = 'Audio $uid'
      ..audioPaths = <String>[audio.path]
      ..srtPath = '${tempDir.path}/$uid.srt'
      ..importedAt = 1
      ..bookKey = bookKey;
    srtBooks.add(book);
    return book;
  }

  Widget buildApp() => ProviderScope(
    overrides: <Override>[
      appProvider.overrideWith((ref) => appModel),
      fushiBooksProvider.overrideWith(
        (ref, language) => Future<List<MediaItem>>.value(epubItems),
      ),
      completedEpubBookKeysOneShotOverride(),
      srtBooksProvider.overrideWith(
        (ref) => Future<List<SrtBook>>.value(srtBooks),
      ),
    ],
    child: TranslationProvider(
      child: withShortcutScope(
        MaterialApp(
          theme: gridShellTheme(),
          home: Scaffold(
            body: ReaderFushiHistoryPage(
              remoteBookSourcesLoader: () async => const <RemoteBookClient>[],
            ),
          ),
        ),
      ),
    ),
  );

  Future<void> openMenu(WidgetTester tester, Finder card) async {
    tester.view.physicalSize = const Size(1400, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();
    expect(card, findsOneWidget);
    final TestGesture right = await tester.startGesture(
      tester.getCenter(card),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await right.up();
    await tester.pumpAndSettle();
  }

  Finder srtCard(String uid) => find.byKey(ValueKey<String>('srt_entry_$uid'));

  /// [label] 是不是渲染在有声工作台行里（而不是快捷位）。
  bool inWorkbenchRow(String label) => find
      .ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate(
          (Widget w) => w.runtimeType.toString() == '_ItemWorkbenchRow',
        ),
      )
      .evaluate()
      .isNotEmpty;

  /// 所有字幕书卡的「重新导入」都是顶层高亮的有声工作台入口（拍板 pr4881c）。
  void expectReimportInWorkbench() {
    expect(find.text(t.srt_book_reimport), findsOneWidget);
    expect(inWorkbenchRow(t.srt_book_reimport), isTrue);
  }

  testWidgets('EPUB 有声书卡：工作台是「重新导入」在上、「制作有声书」紧随', (WidgetTester tester) async {
    await seedEpub('abKey', 'Audio Book');
    final SrtBook paired = seedSrt(uid: 'srtbook_epub_abKey', bookKey: 'abKey');
    await openMenu(tester, srtCard(paired.uid));

    final Finder reimport = find.text(t.srt_book_reimport);
    final Finder studio = find.text(t.audiobook_studio_title);
    expect(reimport, findsOneWidget, reason: '有声书卡的「导入」位是重新导入');
    expect(studio, findsOneWidget, reason: '配上音频后有声书工作室仍要能从书架进（BUG-5827）');
    expect(
      find.text(t.audiobook_import),
      findsNothing,
      reason: '重新导入与「导入有声书」打开同一个对话框，不并列两项',
    );
    expect(
      tester.getTopLeft(reimport).dy,
      lessThan(tester.getTopLeft(studio).dy),
      reason: '拍板 Ew0AxAgycu：导入在上、制作紧随',
    );
  });

  testWidgets('正文由字幕生成的字幕书卡：没有有声书工作室', (WidgetTester tester) async {
    await seedEpub('genKey', 'Generated');
    final SrtBook generated = seedSrt(
      uid: 'srtbook_1700000000000',
      bookKey: 'genKey',
    );
    await openMenu(tester, srtCard(generated.uid));

    expect(
      find.text(t.audiobook_studio_title),
      findsNothing,
      reason: '拿 TTS 给转写稿配音再换掉真实录音没有意义',
    );
    expectReimportInWorkbench();
  });

  testWidgets('没有书行的纯字幕书卡：没有有声书工作室', (WidgetTester tester) async {
    final SrtBook standalone = seedSrt(
      uid: 'srtbook_1700000000001',
      bookKey: '',
    );
    await openMenu(tester, srtCard(standalone.uid));

    expect(find.text(t.audiobook_studio_title), findsNothing);
    expectReimportInWorkbench();
    expect(
      find.text(t.audiobook_card_remove),
      findsNothing,
      reason: '没有书行的字幕书没有「另一半」，移除有声书就是删除',
    );
  });

  testWidgets('从对端下载的配对行（uid 仍是对端键）：照样能进有声书工作室', (WidgetTester tester) async {
    // I1 的配对行判据只看 `srtbook_epub_` 前缀（isPairedSrtBookRow），不比
    // uid == srtbook_epub_<本机 bookKey>：下载来的书落地键与对端不同，uid 保留对端键。
    await seedEpub('localKey', 'Downloaded');
    final SrtBook pair = seedSrt(
      uid: 'srtbook_epub_peerKey',
      bookKey: 'localKey',
    );
    await openMenu(tester, srtCard(pair.uid));

    expect(find.text(t.audiobook_studio_title), findsOneWidget);
    expect(inWorkbenchRow(t.srt_book_reimport), isTrue);
  });

  testWidgets('有声书卡：「移除有声书」排在「重新导入」之后，且与「删除」文案区分', (WidgetTester tester) async {
    await seedEpub('rmKey', 'Remove Me');
    final SrtBook paired = seedSrt(uid: 'srtbook_epub_rmKey', bookKey: 'rmKey');
    await openMenu(tester, srtCard(paired.uid));

    final Finder reimport = find.text(t.srt_book_reimport);
    final Finder remove = find.text(t.audiobook_card_remove);
    expect(remove, findsOneWidget);
    expect(inWorkbenchRow(t.audiobook_card_remove), isTrue);
    expect(
      tester.getTopLeft(reimport).dy,
      lessThan(tester.getTopLeft(remove).dy),
      reason: '拍板 pr4880b：入口放在「重新导入」之后',
    );
    expect(t.audiobook_card_remove, isNot(t.dialog_delete));
  });

  testWidgets('正文由字幕生成的字幕书卡：没有「移除有声书」', (WidgetTester tester) async {
    await seedEpub('genKey3', 'Generated 3');
    final SrtBook generated = seedSrt(
      uid: 'srtbook_1700000000003',
      bookKey: 'genKey3',
    );
    await openMenu(tester, srtCard(generated.uid));
    expect(find.text(t.audiobook_card_remove), findsNothing);
  });

  testWidgets('书卡：导入有声书在上、制作有声书紧随（与有声书卡同一构建点）', (WidgetTester tester) async {
    await seedEpub('plainKey', 'Plain Book');
    await openMenu(
      tester,
      find.byKey(
        ValueKey<String>(
          'book_entry_${ReaderFushiSource.mediaIdentifierFor('plainKey')}',
        ),
      ),
    );

    final Finder import = find.text(t.audiobook_import);
    final Finder studio = find.text(t.audiobook_studio_title);
    expect(import, findsOneWidget);
    expect(studio, findsOneWidget);
    expect(find.text(t.srt_book_reimport), findsNothing);
    expect(find.text(t.audiobook_card_remove), findsNothing);
    expect(
      tester.getTopLeft(import).dy,
      lessThan(tester.getTopLeft(studio).dy),
    );
  });
}
