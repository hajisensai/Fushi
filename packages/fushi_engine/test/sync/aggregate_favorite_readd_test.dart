import 'dart:convert';

import 'package:drift/native.dart';
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/aggregate_snapshot.dart';
import 'package:fushi_engine/sync/aggregate_sync_service.dart';
import 'package:test/test.dart';

FavoriteSentence _sentence(int time, String id) => FavoriteSentence(
  id: id,
  text: 'same',
  bookTitle: 'Book',
  bookKey: 'book',
  sectionIndex: 1,
  normCharOffset: 12,
  createdAt: DateTime.fromMillisecondsSinceEpoch(time),
  color: 'blue',
);
AggregateSnapshot _saved(FavoriteSentence sentence) =>
    AggregateSnapshot(favoriteSentences: <FavoriteSentence>[sentence]);
AggregateSnapshot _deleted(int time) => AggregateSnapshot(
  favoriteSentenceTombstones: <AggregateTombstoneRecord>[
    AggregateTombstoneRecord(
      itemKey: FavoriteSentenceRepository.itemKeyOf(_sentence(100, 'old')),
      deletedAt: time,
    ),
  ],
);
AggregateSnapshot _round(AggregateSnapshot a, AggregateSnapshot b) =>
    AggregateSnapshot.fromJson(
      jsonDecode(
        jsonEncode(AggregateSyncService.mergeSnapshots(a, b).toJson()),
      ),
    );

void main() {
  final AggregateSnapshot stale = _saved(
    _sentence(
      100,
      'old',
    ).withColor('red', DateTime.fromMillisecondsSinceEpoch(900)),
  );
  final AggregateSnapshot deleted = _deleted(200);
  final AggregateSnapshot again = _saved(_sentence(300, 'new'));
  final List<AggregateSnapshot> peers = <AggregateSnapshot>[
    stale,
    deleted,
    again,
  ];
  for (int i = 0; i < 3; i++) {
    for (int j = 0; j < 3; j++) {
      if (i == j) continue;
      final int k = 3 - i - j;
      final AggregateSnapshot a = peers[i], b = peers[j], c = peers[k];
      test('BUG-5142: $i$j$k, wire in both tree shapes and replay', () {
        for (final AggregateSnapshot result in <AggregateSnapshot>[
          _round(_round(a, b), c),
          _round(a, _round(b, c)),
        ]) {
          expect(jsonEncode(result.toJson()), jsonEncode(again.toJson()));
          expect(
            jsonEncode(_round(_round(result, b), a).toJson()),
            jsonEncode(again.toJson()),
          );
          expect(_round(result, _deleted(301)).favoriteSentences, isEmpty);
          expect(
            _round(result, _deleted(300)).favoriteSentences.single.id,
            'new',
          );
        }
      });
      test(
        'BUG-5142: $i$j$k, persistent folds retire old tombstones',
        () async {
          final FushiDatabase db = FushiDatabase.forTesting(
            NativeDatabase.memory(),
          );
          addTearDown(db.close);
          final AggregateSyncService sync = AggregateSyncService(db);
          for (final AggregateSnapshot incoming in <AggregateSnapshot>[
            a,
            b,
            c,
            c,
            b,
            a,
          ]) {
            await sync.foldIntoLocal(incoming);
          }
          final AggregateSnapshot result = await sync
              .materializeLocalSnapshot();
          expect(
            result.favoriteSentences.single.toJson(),
            again.favoriteSentences.single.toJson(),
          );
          expect(result.favoriteSentenceTombstones, isEmpty);
          expect(AggregateSyncService.foldDelta(result, deleted), isNull);
        },
      );
    }
  }
  test(
    'same instant: tie break by identity and merge color on the same incarnation',
    () {
      final AggregateSnapshot other = _saved(_sentence(300, 'another'));
      expect(_round(again, other).toJson(), _round(other, again).toJson());
      final AggregateSnapshot recolored = _saved(
        _sentence(
          300,
          'new',
        ).withColor('green', DateTime.fromMillisecondsSinceEpoch(400)),
      );
      expect(_round(again, recolored).toJson(), recolored.toJson());
      expect(_round(recolored, again).toJson(), recolored.toJson());
    },
  );
  test(
    'write-back rechecks both a newer local add and a newer local delete',
    () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final AggregateSyncService sync = AggregateSyncService(db);
      await sync.applySnapshotToLocal(again);
      await sync.applySnapshotToLocal(stale);
      await sync.applySnapshotToLocal(deleted);
      final AggregateSnapshot kept = await sync.materializeLocalSnapshot();
      expect(kept.favoriteSentences.single.id, 'new');
      expect(kept.favoriteSentenceTombstones, isEmpty);
      await sync.applySnapshotToLocal(_deleted(400));
      await sync.applySnapshotToLocal(again);
      final AggregateSnapshot removed = await sync.materializeLocalSnapshot();
      expect(removed.favoriteSentences, isEmpty);
      expect(removed.favoriteSentenceTombstones.single.deletedAt, 400);
    },
  );
}
