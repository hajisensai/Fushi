import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/epub/book_import_landing.dart';
import 'package:fushi_engine/media/audiobook/standalone_subtitle_book.dart';
import 'package:fushi/src/ops/ctl_discovery_stream_routes.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';

import '../helpers/memory_prefs.dart';

/// `discover stream`：只认在线播放得了的结果；撤销只删这次新建且没听过的那本。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  declareMemoryMediaSourceDb();

  late FushiDatabase db;
  late FushiOp op;
  bool created = true;
  bool restored = false;

  const DiscoveryResourceItem audio = DiscoveryResourceItem(
    sourceId: 's',
    id: 'a',
    title: 'Momo',
    kind: DiscoveryMediaKind.audiobook,
    payloadKind: DiscoveryPayloadKind.httpFile,
  );
  const DiscoveryResourceItem other = DiscoveryResourceItem(
    sourceId: 's',
    id: 'b',
    title: 'Zip',
    kind: DiscoveryMediaKind.novel,
    payloadKind: DiscoveryPayloadKind.httpFile,
  );

  setUp(() {
    created = true;
    restored = false;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    op = buildDiscoveryStreamOpsFor(
      database: () => db,
      gates: OpGates.fake(),
      discovery: () => const OpAvailability.available(),
      resultOf: (String id) =>
          <String, DiscoveryResourceItem>{'r1': audio, 'r2': other}[id],
      canStream: (DiscoveryResourceItem item) =>
          item.kind == DiscoveryMediaKind.audiobook,
      stream: (DiscoveryResourceItem item) async {
        final SrtBook book = SrtBook()
          ..uid = 'srt1'
          ..title = item.title
          ..srtPath = '/a.srt'
          ..importedAt = 1
          ..bookKey = 'Momo';
        if (await db.getSrtBookByUid('srt1') == null) {
          await db.insertEpubBook(
            EpubBooksCompanion.insert(
              bookKey: 'Momo',
              title: 'Momo',
              epubPath: '/m',
              extractDir: rootRegistry.toStored('/m'),
              chapterCount: 1,
              chaptersJson: '[]',
              importedAt: 1,
              format: const Value<String>('epub'),
            ),
          );
          await SrtBookRepository(db).save(book);
        }
        return (
          book: book,
          created: created
              ? StandaloneSubtitleBookImport(
                  book: book,
                  cuesNotSplit: null,
                  body: BookImportLanding(bookKey: 'Momo', restored: restored),
                )
              : null,
        );
      },
    ).single;
  });
  tearDown(() => db.close());

  Future<Map<String, Object?>> call(String id) async =>
      (await op.route.invoke(
            CtlCall(
              method: 'POST',
              path: op.route.pattern,
              body: <String, Object?>{'id': id},
            ),
          ))!
          as Map<String, Object?>;

  Future<OpUndoOutcome> undo(Map<String, Object?> result) =>
      op.undo!.revert(<String, Object?>{'creation': result['creation']});

  test('放上书架，返回能直接打开的键', () async {
    final Map<String, Object?> result = await call('r1');
    expect(result['key'], 'book:Momo');
    expect(result['created'], isTrue);
  });

  test('没有的结果 404；不能在线播放的拒绝', () async {
    await expectLater(
      call('nope'),
      throwsA(isA<CtlFailure>().having((CtlFailure f) => f.status, 's', 404)),
    );
    await expectLater(call('r2'), throwsA(isA<CtlFailure>()));
  });

  test('撤销：没听过就删掉；听过就留着；本来就有的不动', () async {
    expect(op.id, 'online.discovery.stream');
    final Map<String, Object?> fresh = await call('r1');
    expect((await undo(fresh)).status, OpUndoStatus.done);
    expect(await db.getSrtBookByUid('srt1'), isNull);
    expect(await db.getEpubBook('Momo'), isNull);

    final Map<String, Object?> result = await call('r1');
    await AudiobookStateStore(
      db,
    ).recordLocalPosition(await SrtBookRepository(db).stateKeyOf('srt1'), 500);
    expect((await undo(result)).status, OpUndoStatus.superseded);
    expect(await db.getSrtBookByUid('srt1'), isNotNull);
    expect(await db.getEpubBook('Momo'), isNotNull);

    restored = true;
    final Map<String, Object?> replaced = await call('r1');
    expect(replaced.containsKey('creation'), isFalse, reason: '正文换进了用户原有的行');

    created = false;
    final Map<String, Object?> held = await call('r1');
    expect(held.containsKey('creation'), isFalse);
    expect((await undo(held)).status, OpUndoStatus.superseded);
    expect(await db.getSrtBookByUid('srt1'), isNotNull);
  });

  test('撤销：期间标成读完 / 换成了另一本同键的书就留着，库里原样', () async {
    final Map<String, Object?> result = await call('r1');
    final EpubBookRow made = (await db.getEpubBook('Momo'))!;
    await (db.update(
      db.epubBooks,
    )..where((t) => t.bookKey.equals('Momo'))).write(
      EpubBooksCompanion(completedAt: Value<DateTime?>(DateTime(2026))),
    );
    expect((await undo(result)).status, OpUndoStatus.superseded);
    final EpubBookRow kept = (await db.getEpubBook('Momo'))!;
    expect((kept.uid, kept.completedAt), (made.uid, DateTime(2026)));

    await (db.update(
      db.epubBooks,
    )..where((t) => t.bookKey.equals('Momo'))).write(
      const EpubBooksCompanion(
        completedAt: Value<DateTime?>(null),
        importedAt: Value<int>(2),
      ),
    );
    expect((await undo(result)).status, OpUndoStatus.superseded);
    expect(await db.getSrtBookByUid('srt1'), isNotNull);
    expect(await db.getEpubBook('Momo'), isNotNull);
  });

  test('已有的那本上了锁：拒绝，不说出它在库里', () async {
    await call('r1');
    created = false;
    await db.setMediaLocked(TagHostKind.epub, 'Momo', true);
    await expectLater(
      call('r1'),
      throwsA(
        isA<CtlFailure>().having(
          (CtlFailure f) => f.message,
          'message',
          isNot(contains('Momo')),
        ),
      ),
    );
  });
}
