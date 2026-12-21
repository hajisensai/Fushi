import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/leaderboard/local_shelf.dart';
import 'package:fushi_server/src/leaderboard_store.dart';
import 'package:test/test.dart';

void main() {
  test('同来源重复写不累加，不同来源等量计入，关闭上传后移出下次快照', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'rank-account-',
    );
    addTearDown(() => root.delete(recursive: true));
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    const ServerLeaderboardAccount account = ServerLeaderboardAccount(
      recoveryCode: 'test-only',
      accountId: 'same',
      consentAt: 1,
    );
    ServerLeaderboardStore store(int id) =>
        ServerLeaderboardStore(supportRoot: root, profileId: id);
    final List<int> profiles = <int>[];
    for (int i = 0; i < 2; i++) {
      final int id = await db.insertProfile(
        ProfilesCompanion.insert(name: 'p$i', createdAt: 0, updatedAt: 0),
      );
      profiles.add(id);
      await store(id).write(account);
      final StudySegmentsCompanion segment = StudySegmentsCompanion.insert(
        uid: 'segment-$i',
        deviceId: 'same-device',
        mediaKind: 'book',
        mediaKey: 'book',
        title: 'sample',
        startAt: 10,
        endAt: 20,
        dateKey: '2026-11-01',
        hour: 11,
        chars: const Value<int>(20),
        updatedAt: 10,
        profileId: Value<int>(id),
      );
      await db.upsertStudySegment(segment);
      await db.upsertStudySegment(segment);
    }
    Future<int> total() async {
      final LocalShelf shelf = await buildAccountShelf(
        db,
        profileId: profiles.first,
        account: account,
        defaultBaseUrl: Uri.parse('https://rank.example'),
        now: DateTime.utc(2026, 11, 2),
        readProfile: (int id) => store(id).read(),
      );
      return shelf.daily.single.chars;
    }

    expect(await total(), 40);
    await store(profiles.last).write(account.copyWith(uploadEnabled: false));
    expect(await total(), 20);
  });
}
