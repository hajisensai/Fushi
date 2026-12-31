// 「已删除的笔记」（拍板 1CJ-08rDtS 选 b，srs_trash.dart）：清单、恢复与撤销、永久删除（只在本机）；
// 过时的选择（别处已恢复 / 已清除）不能误清、也不能恢复出一条空笔记。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_engine/srs/srs_browse_ops.dart';
import 'package:fushi_engine/srs/srs_builtin.dart' show srsLapisFieldId;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_media_sync.dart';
import 'package:fushi_engine/srs/srs_purge.dart';
import 'package:fushi_engine/srs/srs_remote_store.dart';
import 'package:fushi_engine/srs/srs_trash.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

import 'support/srs_bulk_fixture.dart';
import 'support/srs_remote_wire.dart';

/// 过了回收宽限期的媒体文件（刚写的文件不收，见 [kSrsMediaGcGrace]）。
File _settledMedia(Directory root, String name) => File('${root.path}/$name')
  ..writeAsBytesSync(<int>[1])
  ..setLastModifiedSync(
    DateTime.now().subtract(kSrsMediaGcGrace + const Duration(hours: 1)),
  );

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late SrsDbStore s;
  final String expression = srsLapisFieldId(kBulkUid, 'Expression');
  final String sentence = srsLapisFieldId(kBulkUid, 'Sentence');

  setUp(() async => s = (await BulkFixture.open(notes: 0)).store);

  Future<String> add(String word, {String text = ''}) => s.createNote(
    noteTypeId: s.lapisNoteTypeId,
    fieldsById: <String, String>{expression: word, sentence: text},
  );
  Future<Set<String>> listed() async => (await srsTrashIds(s)).toSet();

  test('清单：只有已删除的；标题退到第一个非空字段；按段取，总数不变', () async {
    final String cat = await add('猫', text: '<img src="cat.png">');
    final String blank = await add('', text: '例句');
    final String alive = await add('犬');
    await s.deleteNote(cat);
    await s.deleteNote(blank);
    final SrsTrashPage page = await s.trash();
    expect(page.total, 2);
    final Map<String, SrsTrashEntry> byId = <String, SrsTrashEntry>{
      for (final SrsTrashEntry e in page.entries) e.noteId: e,
    };
    expect(byId.keys.toSet(), <String>{cat, blank});
    expect(byId[cat]!.label, '猫');
    expect(byId[cat]!.hasMedia, isTrue);
    expect(byId[blank]!.label, '例句');
    expect(byId[blank]!.hasMedia, isFalse);
    expect(byId[cat]!.deckId, s.defaultDeckId);
    expect(byId[cat]!.pendingDecision, isFalse);
    expect(
      byId[cat]!.mediaKeptUntil - byId[cat]!.deletedAt,
      kSrsMediaRetention.inMilliseconds,
    );
    final SrsTrashPage first = await s.trash(limit: 1);
    final SrsTrashPage second = await s.trash(limit: 1, offset: 1);
    expect(<int>[first.total, second.total], <int>[2, 2]);
    expect(
      <String>{first.entries.single.noteId, second.entries.single.noteId},
      <String>{cat, blank},
    );
    expect((await s.trash(ids: <String>[cat, alive])).total, 1);
  });

  test('恢复：笔记与卡片回来；撤销重新删除；不在清单里的跳过', () async {
    final String cat = await add('猫');
    final String alive = await add('犬');
    await s.deleteNote(cat);
    final SrsBatchOutcome out = await srsRestoreTrash(s, <String>[cat, alive]);
    expect(out.changed, 1);
    expect((await s.note(cat))!.deletedAt, isNull);
    expect(await s.cardsOfNote(cat), isNotEmpty);
    expect(await listed(), isEmpty);
    expect((await out.revert!(s)).complete, isTrue);
    expect(await listed(), <String>{cat});
  });

  test('永久删除：只清还在清单里的；独占媒体给了目录当场删；清掉的不再列出，恢复不会冒出空笔记', () async {
    final Directory root = Directory.systemTemp.createTempSync('srs_trash_');
    addTearDown(() => root.deleteSync(recursive: true));
    File media(String n) => _settledMedia(root, n);
    final File only = media('only.png');
    final File shared = media('shared.png');
    final String cat = await add(
      '猫',
      text: '<img src="only.png"><img src="shared.png">',
    );
    final String alive = await add('犬', text: '<img src="shared.png">');
    final String restored = await add('鳥');
    await s.deleteNote(cat);
    await s.deleteNote(restored);
    final List<String> stale = <String>[cat, restored, alive];
    await s.restoreNote(restored);

    final SrsTrashPurge r = await srsPurgeTrash(
      s,
      stale,
      kept: SrsPurgeKept.leave,
      mediaRoot: root,
    );
    expect(r, (notes: 1, keptLibraries: 0));
    expect((await s.note(restored))!.field(expression), '鳥');
    expect((await s.note(alive))!.field(expression), '犬');
    expect(only.existsSync(), isFalse);
    expect(shared.existsSync(), isTrue);
    expect(await listed(), isEmpty);
    expect((await srsRestoreTrash(s, <String>[cat])).changed, 0);
    expect((await s.note(cat))?.deletedAt, isNot(isNull), reason: '不冒空笔记');
  });

  test('没给媒体目录：独占媒体记成候选，下次维护时收', () async {
    final Directory root = Directory.systemTemp.createTempSync('srs_trash_');
    addTearDown(() => root.deleteSync(recursive: true));
    final File only = _settledMedia(root, 'only.png');
    final String cat = await add('猫', text: '<img src="only.png">');
    await s.deleteNote(cat);
    await srsPurgeTrash(s, <String>[cat], kept: SrsPurgeKept.leave);
    expect(only.existsSync(), isTrue);
    // 别的笔记随后一次带目录的清除把候选一起收掉。
    final String dog = await add('犬');
    await s.deleteNote(dog);
    await srsPurgeTrash(
      s,
      <String>[dog],
      kept: SrsPurgeKept.leave,
      mediaRoot: root,
    );
    expect(only.existsSync(), isFalse);
  });

  test('远程：清单经线格式与主机上直接读到的相同，能恢复；没有彻底清除', () async {
    final String cat = await add('猫', text: '[sound:a.mp3]');
    await s.deleteNote(cat);
    final SrsRemoteStoreService service = SrsRemoteStoreService(
      readStore: () async => s,
      readMedia: (String _) async => null as Uint8List?,
    );
    Future<Object?> call(String op, Map<String, Object?> args) async {
      final (int status, Map<String, Object?> body) = await srsRemoteRoute(
        service,
        <String, Object?>{
          'profile': kBulkUid,
          'op': op,
          'args': args,
          'request': 'r-$op',
        },
      );
      expect(status, 200, reason: '$op → $body');
      return body['result'];
    }

    final SrsTrashPage here = await s.trash();
    final SrsTrashPage there = SrsCollectionOp.trash.decodeResult(
      await call('trash', const <String, Object?>{}),
    );
    expect(
      jsonEncode(SrsRemoteWire.trash(there)),
      jsonEncode(SrsRemoteWire.trash(here)),
    );
    final SrsEditUndo undo = SrsCollectionOp.editFieldsUndoable.decodeResult(
      await call(
        'editFieldsUndoable',
        SrsCollectionOp.editFieldsUndoable.encodeRequest(<SrsFieldChange>[
          SrsFieldChange(SrsEntityKind.note, cat, SrsFieldKeys.deleted, null),
        ]),
      ),
    );
    expect(undo.entityCount, 1);
    expect(await listed(), isEmpty);
    expect(
      SrsCollectionOp.wireNames.where(
        (String n) => n.toLowerCase().contains('purge'),
      ),
      isEmpty,
      reason: '彻底清除不可恢复：没有远程入口',
    );
  });
}
