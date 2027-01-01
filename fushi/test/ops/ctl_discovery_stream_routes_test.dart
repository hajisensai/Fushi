import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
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
        return (book: book, created: created);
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
    final Map<String, Object?> result = await call('r1');
    await AudiobookStateStore(
      db,
    ).recordLocalPosition(await SrtBookRepository(db).stateKeyOf('srt1'), 500);
    expect((await undo(result)).status, OpUndoStatus.superseded);
    expect(await db.getSrtBookByUid('srt1'), isNotNull);

    await db.deleteSrtBookByUid('srt1');
    await db.deleteEpubBook('Momo');
    final Map<String, Object?> fresh = await call('r1');
    expect((await undo(fresh)).status, OpUndoStatus.done);
    expect(await db.getSrtBookByUid('srt1'), isNull);
    expect(await db.getEpubBook('Momo'), isNull);

    created = false;
    final Map<String, Object?> held = await call('r1');
    expect(held.containsKey('creation'), isFalse);
    expect((await undo(held)).status, OpUndoStatus.superseded);
    expect(await db.getSrtBookByUid('srt1'), isNotNull);
  });
}
