import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';

/// 反馈 NRFGJuBBVY：覆写已有卡片要能撤销，且撤销不碰别处后来改过的内容。
void main() {
  const AnkiNoteHandle note = AnkiNoteHandle(collection: 'c', noteId: 7);

  test('只记变了的字段；撤销只写回它们', () async {
    Map<String, String> card = <String, String>{'Word': '猫', 'Sentence': '旧句'};
    final MinedNoteOverwriteResult result = await runMinedNoteOverwrite(
      note: note,
      read: (_) async => Map<String, String>.of(card),
      update: () async {
        card['Sentence'] = '新句';
        return const MineOutcome.success(note: note);
      },
    );
    expect(result.outcome.result, MineResult.success);
    expect(result.undo!.before, <String, String>{'Sentence': '旧句'});

    final List<Map<String, String>> writes = <Map<String, String>>[];
    await runMinedNoteOverwriteUndo(
      overwrite: result.undo!,
      read: (_) async => card,
      write: (_, Map<String, String> fields) async => writes.add(fields),
    );
    expect(writes, <Map<String, String>>[
      <String, String>{'Sentence': '旧句'},
    ]);
  });

  test('覆写前读不到原样就不写', () async {
    bool wrote = false;
    Future<MinedNoteOverwriteResult> attempt(MinedNoteFieldReader read) =>
        runMinedNoteOverwrite(
          note: note,
          read: read,
          update: () async {
            wrote = true;
            return const MineOutcome.success(note: note);
          },
        );
    expect(
      (await attempt((_) async => throw Exception('offline'))).outcome.result,
      MineResult.error,
    );
    expect((await attempt((_) async => null)).outcome.result, MineResult.error);
    expect(wrote, isFalse);
  });

  test('覆写报失败但卡其实变了：照样撤得回', () async {
    Map<String, String> card = <String, String>{'Sentence': '旧句'};
    final MinedNoteOverwriteResult result = await runMinedNoteOverwrite(
      note: note,
      read: (_) async => Map<String, String>.of(card),
      update: () async {
        card = <String, String>{'Sentence': '新句'};
        return MineOutcome.failure('timeout');
      },
    );
    expect(result.outcome.result, MineResult.error);
    expect(result.undo!.before['Sentence'], '旧句');
  });

  test('覆写之后又被改过、或卡没了：不写', () async {
    const MinedNoteOverwrite overwrite = MinedNoteOverwrite(
      note: note,
      before: <String, String>{'Sentence': '旧句'},
      after: <String, String>{'Sentence': '新句'},
    );
    Future<void> undo(Map<String, String>? card) => runMinedNoteOverwriteUndo(
      overwrite: overwrite,
      read: (_) async => card,
      write: (_, _) async => fail('must not write'),
    );
    await expectLater(
      undo(<String, String>{'Sentence': '用户手改'}),
      throwsA(
        isA<MinedNoteUndoException>().having(
          (MinedNoteUndoException e) => e.failure,
          'failure',
          MinedNoteUndoFailure.changedSince,
        ),
      ),
    );
    await expectLater(
      undo(null),
      throwsA(
        isA<MinedNoteUndoException>().having(
          (MinedNoteUndoException e) => e.failure,
          'failure',
          MinedNoteUndoFailure.noteGone,
        ),
      ),
    );
  });

  group('按字段改（拍板台 W_Qgzh5FzV）', () {
    late Map<String, String> card;
    late List<Map<String, String>> writes;
    setUp(() {
      card = <String, String>{'Word': '猫', 'Meaning': '旧', 'Hint': 'h'};
      writes = <Map<String, String>>[];
    });
    Future<MinedNoteOverwrite?> edit(
      Map<String, String> fields, {
      MinedNoteFieldWriter? write,
    }) => runMinedNoteFieldEdit(
      note: note,
      fields: fields,
      read: (_) async => Map<String, String>.of(card),
      write:
          write ??
          (_, Map<String, String> f) async {
            writes.add(f);
            card.addAll(f);
          },
    );

    test('只写真的变了的字段，撤销凭据带旧值', () async {
      final MinedNoteOverwrite? change = await edit(<String, String>{
        'Word': '猫',
        'Meaning': '新',
      });
      expect(writes, <Map<String, String>>[
        <String, String>{'Meaning': '新'},
      ]);
      expect(change!.before, <String, String>{'Meaning': '旧'});
      expect(change.after, <String, String>{'Meaning': '新'});
      expect(await edit(<String, String>{'Meaning': '新'}), isNull);
    });

    test('卡上没有的字段：一个都不写', () async {
      await expectLater(
        edit(<String, String>{'Meaning': '新', 'Nope': 'x'}),
        throwsA(
          isA<MinedNoteEditException>().having(
            (MinedNoteEditException e) => e.unknownFields,
            'unknownFields',
            <String>['Nope'],
          ),
        ),
      );
      expect(writes, isEmpty);
    });

    test('写报失败：卡变了算改成、没变照抛', () async {
      final MinedNoteOverwrite? landed = await edit(
        <String, String>{'Meaning': '新'},
        write: (_, Map<String, String> f) async {
          card.addAll(f);
          throw Exception('timeout');
        },
      );
      expect(landed!.before, <String, String>{'Meaning': '旧'});
      await expectLater(
        edit(<String, String>{
          'Meaning': '又新',
        }, write: (_, _) async => throw Exception('refused')),
        throwsException,
      );
    });
  });
}
