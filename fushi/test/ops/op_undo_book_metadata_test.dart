import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/item_scrape/item_scrape_store.dart';
import 'package:fushi_engine/media/metadata/books/rakuten_books.dart';

import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/metadata/book_metadata_scrape_facade.dart';
import 'package:fushi/src/media/metadata/book_metadata_scraper.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/ctl_book_metadata_routes.dart';
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_database_restore.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi/src/ops/op_routes.dart';

import 'book_metadata_test_fixture.dart';

/// 读完作者后停住这个事务，在测试的外层 Zone 发起用户写入。
/// 外部写入绝不能继承撤销事务的 executor。
final class _AfterRead extends QueryInterceptor {
  bool armed = false;
  final Completer<void> reached = Completer<void>();
  final Completer<void> proceed = Completer<void>();

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final List<Map<String, Object?>> rows = await executor.runSelect(
      statement,
      args,
    );
    if (armed && statement.contains('epub_books')) {
      armed = false;
      reached.complete();
      await proceed.future;
    }
    return rows;
  }
}

/// 书的元数据写回（`book.scrape.apply`）的撤销往返：经 `OpInvoker` 以模型身份执行，
/// 撤销载荷先过一遍 JSON（与持久化进 `ai_agent_actions` 后再撤销同一形态）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FushiDatabase db;
  late _AfterRead gate;
  late Directory thumbs;
  late BookMetaTestModel model;
  late OpCatalog catalog;
  late OpInvoker invoker;

  setUp(() async {
    gate = _AfterRead();
    db = FushiDatabase.forTesting(NativeDatabase.memory().interceptWith(gate));
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    thumbs = await Directory.systemTemp.createTemp('fushi_book_undo_');
    model = BookMetaTestModel(db, prefs, thumbs);
    MediaSource.setDatabase(db);
    bookMetadataFacadeFactory = ({RakutenBooksCredentials? rakuten}) =>
        BookMetadataScrapeFacade(
          scraper: offlineScraper(
            subjects: <String, Map<String, Object?>>{
              '21': bangumiSubject('21', 'Candidate', cn: '候选标题'),
            },
          ),
          downloadImage: fakeDownloader(thumbs),
        );
    final OpContext context = OpContext(ref: BookMetaRef(model));
    catalog = buildAppOpCatalog(context, buildDomainOpRoutes(context));
    invoker = OpInvoker(catalog);
  });

  tearDown(() async {
    bookMetadataFacadeFactory = BookMetadataScrapeFacade.new;
    await db.close();
    if (thumbs.existsSync()) await thumbs.delete(recursive: true);
  });

  Future<OpInvocation> run(String id, Map<String, Object?> args) =>
      invoker.invoke(
        id,
        args,
        caller: OpCaller.model,
        captureUndo: true,
        grantedGates: <String>{
          for (final OpParam g in catalog[id]!.spec.gateParams) g.name,
        },
      );

  Future<OpUndoStatus> undo(OpInvocation invocation) async {
    final Map<String, Object?> payload =
        jsonDecode(jsonEncode(invocation.undo!.storagePayload))
            as Map<String, Object?>;
    return (await catalog[invocation.op.id]!.undo!.revert(payload)).status;
  }

  Future<MediaItem> item(String key) async =>
      (await ReaderFushiSource.instance.mediaItemForBookKey(key))!;

  Future<BookMetadataState> state(String key) async =>
      BookMetadataScrapeFacade().currentState(
        appModel: model,
        item: await item(key),
      );

  File image(int seed) =>
      File('${thumbs.path}/manual_$seed.jpg')..writeAsBytesSync(fakeJpeg(seed));

  test('公共快照撤销将比较和写入交给同一个事务，保留并发作者修改', () async {
    await seedBook(db, '并发', author: '操作结果');
    final OpDescribeKit kit = OpDescribeKit(OpContext(ref: BookMetaRef(model)));
    final OpUndo undo = kit.snapshotUndo(
      ownedFields: const <String>{'author'},
      read: (Map<String, String> params) async => fail('撤销阶段不能再次从路由读取'),
      newValue: (CtlCall call, Object? result) => result,
      restore: databaseRestore(kit, (
        FushiDatabase database,
        Map<String, Object?> payload,
        Set<String> fields,
      ) async {
        final EpubBookRow? current = await database.getEpubBook('并发');
        if (!fields.contains('author') || current?.author != payload['new']) {
          return const OpUndoOutcome.superseded();
        }
        await database.updateEpubBookAuthor('并发', payload['old'] as String?);
        return const OpUndoOutcome.done();
      }),
    );
    const Map<String, Object?> payload = <String, Object?>{
      'old': '原作者',
      'new': '操作结果',
    };
    gate.armed = true;
    final Future<OpUndoOutcome> pending = undo.revert(payload);
    await gate.reached.future;
    final Future<void> userWrite = db.updateEpubBookAuthor('并发', '用户写入');
    gate.proceed.complete();
    expect((await pending).status, OpUndoStatus.done);
    await userWrite;
    expect((await db.getEpubBook('并发'))!.author, '用户写入');
    expect((await undo.revert(payload)).status, OpUndoStatus.superseded);
  });

  test('字段比较忽略映射顺序，拒绝类型不同的同形文本', () {
    expect(
      OpDescribeKit.sameJson(
        <String, int>{'a': 1, 'b': 2},
        <String, int>{'b': 2, 'a': 1},
      ),
      isTrue,
    );
    expect(OpDescribeKit.sameJson('1', 1), isFalse);
    expect(OpDescribeKit.sameJson('null', null), isFalse);
  });

  test('三条操作都有描述：两条 read、写回是可撤销的 write', () {
    expect(catalog['book.scrape.search']!.risk, OpRisk.read);
    expect(catalog['book.scrape.get']!.risk, OpRisk.read);
    expect(catalog['book.scrape.apply']!.risk, OpRisk.write);
    expect(catalog['book.scrape.apply']!.undo, isNotNull);
  });

  test('换封面 + 显示名 → 撤销：旧封面从备份拷回、显示名清除', () async {
    await seedBook(db, '猫');
    await BookMetadataScrapeFacade().applyToBook(
      appModel: model,
      item: await item('猫'),
      cover: image(1),
    );
    final BookMetadataState original = await state('猫');

    final OpInvocation applied = await run(
      'book.scrape.apply',
      <String, Object?>{
        'key': 'book:猫',
        'id': '21',
        'fields': <String>['cover', 'title'],
      },
    );
    final BookMetadataState after = await state('猫');
    expect(after.overrideTitle, '候选标题');
    expect(after.coverSha, isNot(original.coverSha));

    expect(await undo(applied), OpUndoStatus.done);
    final BookMetadataState restored = await state('猫');
    expect(restored.coverSha, original.coverSha);
    expect(restored.overrideTitle, isNull);
  });

  test('执行前没有 override 封面 → 撤销清除封面', () async {
    await seedBook(db, '犬');
    final OpInvocation applied = await run(
      'book.scrape.apply',
      <String, Object?>{'key': 'book:犬', 'id': '21'},
    );
    expect((await state('犬')).coverSha, isNotNull);
    expect(await undo(applied), OpUndoStatus.done);
    expect((await state('犬')).coverSha, isNull);
  });

  test('执行后用户又手动换了封面 → superseded，不覆盖', () async {
    await seedBook(db, '鸟');
    final OpInvocation applied = await run(
      'book.scrape.apply',
      <String, Object?>{'key': 'book:鸟', 'id': '21'},
    );
    await BookMetadataScrapeFacade().applyToBook(
      appModel: model,
      item: await item('鸟'),
      cover: image(9),
    );
    final String? manual = (await state('鸟')).coverSha;
    expect(await undo(applied), OpUndoStatus.superseded);
    expect((await state('鸟')).coverSha, manual);
  });

  test('显示名改动后又改回相同值也不能覆盖用户修改', () async {
    await seedBook(db, '改名');
    final OpInvocation applied = await run(
      'book.scrape.apply',
      <String, Object?>{
        'key': 'book:改名',
        'id': '21',
        'fields': <String>['title'],
      },
    );
    final MediaItem book = await item('改名');
    for (final String title in <String>['另一个名字', '候选标题']) {
      await ReaderFushiSource.instance.setOverrideTitleFromMediaItem(
        item: book,
        title: title,
      );
    }
    expect(await undo(applied), OpUndoStatus.superseded);
    expect((await state('改名')).overrideTitle, '候选标题');
  });

  test('旧记录缺少显示名版本时不得猜测覆盖', () async {
    await seedBook(db, '旧记录');
    final OpInvocation applied = await run(
      'book.scrape.apply',
      <String, Object?>{
        'key': 'book:旧记录',
        'id': '21',
        'fields': <String>['title'],
      },
    );
    final Map<String, Object?> legacy =
        jsonDecode(jsonEncode(applied.undo!.payload)) as Map<String, Object?>;
    (legacy['before']! as Map).remove('titleVersions');
    expect(
      (await applied.op.undo!.revert(legacy)).status,
      OpUndoStatus.superseded,
    );
    expect((await state('旧记录')).overrideTitle, '候选标题');
  });

  test('只动了封面时，之后手动改名不算覆盖（只比这次动过的字段）', () async {
    await seedBook(db, '鱼');
    final OpInvocation applied = await run(
      'book.scrape.apply',
      <String, Object?>{'key': 'book:鱼', 'id': '21'},
    );
    await ReaderFushiSource.instance.setOverrideTitleFromMediaItem(
      item: await item('鱼'),
      title: '用户改的名',
    );
    expect(await undo(applied), OpUndoStatus.done);
    final BookMetadataState now = await state('鱼');
    expect(now.coverSha, isNull);
    expect(now.overrideTitle, '用户改的名');
  });

  test('BUG-6325：已有系列共用横幅 → book.scrape.apply 换横幅 → 撤销还原原共用横幅', () async {
    await seedBook(db, '横幅书');
    final Directory itemImagesDir = Directory('${thumbs.path}/item_images')
      ..createSync(recursive: true);
    final ItemScrapeStore itemStore = ItemScrapeStore(
      db,
      imagesDirectory: itemImagesDir,
    );
    final ItemScrapeKey key = (await itemScrapeKeyForBook(
      db,
      await item('横幅书'),
    ))!;
    // 写入执行前的系列共用横幅（shared = true）。
    final File oldBannerFile = image(42);
    const String oldBannerUrl = 'https://img/series_banner_42.jpg';
    final String? seededPath = await itemStore.writeScrapedSharedImageFromFile(
      key,
      MediaImageKind.backdrop,
      oldBannerFile,
      sourceUrl: oldBannerUrl,
    );
    expect(seededPath, isNotNull);
    final List<int> oldBytes = File(seededPath!).readAsBytesSync();

    // 注入返回带 backdropUrl 候选的门面，且共用同一 itemImagesDir。
    bookMetadataFacadeFactory = ({RakutenBooksCredentials? rakuten}) =>
        BookMetadataScrapeFacade(
          scraper: _BackdropScraper(
            backdropUrl: 'https://img/new_banner_99.jpg',
          ),
          downloadImage: fakeDownloader(thumbs),
          itemImagesDirectory: itemImagesDir,
        );

    final OpInvocation applied = await run(
      'book.scrape.apply',
      <String, Object?>{
        'key': 'book:横幅书',
        'id': '21',
        'fields': <String>['details'],
      },
    );
    final ItemImageRow? afterRow = await itemStore.firstImage(
      key,
      MediaImageKind.backdrop,
    );
    expect(afterRow, isNotNull);
    expect(afterRow!.sourceUrl, 'https://img/new_banner_99.jpg');
    expect(isItemSharedImageRow(afterRow), isFalse);

    expect(await undo(applied), OpUndoStatus.done);
    final ItemImageRow? restoredRow = await itemStore.firstImage(
      key,
      MediaImageKind.backdrop,
    );
    expect(restoredRow, isNotNull);
    expect(restoredRow!.sourceUrl, oldBannerUrl);
    expect(restoredRow.userChosen, isFalse);
    expect(isItemSharedImageRow(restoredRow), isTrue);
    expect(
      File(rootRegistry.resolve(restoredRow.path)).readAsBytesSync(),
      oldBytes,
    );
  });

  test('BUG-6325：执行前无横幅 → book.scrape.apply 写横幅 → 撤销清除；用户后改横幅则保留', () async {
    await seedBook(db, '新横幅');
    final Directory itemImagesDir = Directory('${thumbs.path}/item_images2')
      ..createSync(recursive: true);
    final ItemScrapeStore itemStore = ItemScrapeStore(
      db,
      imagesDirectory: itemImagesDir,
    );
    final ItemScrapeKey key = (await itemScrapeKeyForBook(
      db,
      await item('新横幅'),
    ))!;
    bookMetadataFacadeFactory = ({RakutenBooksCredentials? rakuten}) =>
        BookMetadataScrapeFacade(
          scraper: _BackdropScraper(
            backdropUrl: 'https://img/new_banner_77.jpg',
          ),
          downloadImage: fakeDownloader(thumbs),
          itemImagesDirectory: itemImagesDir,
        );

    final OpInvocation first = await run('book.scrape.apply', <String, Object?>{
      'key': 'book:新横幅',
      'id': '21',
      'fields': <String>['details'],
    });
    expect(await itemStore.firstImage(key, MediaImageKind.backdrop), isNotNull);
    expect(await undo(first), OpUndoStatus.done);
    expect(await itemStore.firstImage(key, MediaImageKind.backdrop), isNull);

    // 再次写回后，用户手动选了新横幅：撤销恢复文字资料，但不覆盖用户选的横幅。
    final OpInvocation second = await run(
      'book.scrape.apply',
      <String, Object?>{
        'key': 'book:新横幅',
        'id': '21',
        'fields': <String>['details'],
      },
    );
    await itemStore.setUserImageFromFile(
      key,
      MediaImageKind.backdrop,
      image(88),
      sourceUrl: 'https://img/user_88.jpg',
    );
    expect(await undo(second), OpUndoStatus.done);
    final ItemImageRow? userRow = await itemStore.firstImage(
      key,
      MediaImageKind.backdrop,
    );
    expect(userRow, isNotNull);
    expect(userRow!.userChosen, isTrue);
    expect(userRow.sourceUrl, 'https://img/user_88.jpg');
  });
}

class _BackdropScraper extends BookMetadataScraper {
  _BackdropScraper({required this.backdropUrl});

  final String backdropUrl;

  @override
  Future<BookScrapeCandidate?> fetchById(String subjectId) async =>
      BookScrapeCandidate(
        subjectId: subjectId,
        title: '候选标题',
        coverUrl: 'https://img/$subjectId.jpg',
        source: BookScrapeSource.bangumi,
        summary: 'scraped summary',
        backdropUrl: backdropUrl,
      );
}
