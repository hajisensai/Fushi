import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:fushi/src/utils/misc/local_audio_db.dart';

/// 英语词头带大写（句首 / 专名 / 词典收词习惯）而本地音频库按小写收词时，
/// 精确匹配查不到音频。查询改为原词优先、未命中再按大小写变体逐个试。
void main() {
  late Directory dir;
  late String dbPath;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('fushi_local_audio_case');
    dbPath = '${dir.path}/audio.db';
    final Database db = sqlite3.open(dbPath);
    db.execute(
      'CREATE TABLE entries (expression TEXT, reading TEXT, file TEXT, source TEXT)',
    );
    db.execute("INSERT INTO entries VALUES ('apple',NULL,'apple.mp3','forvo')");
    db.execute(
      "INSERT INTO entries VALUES ('Polish',NULL,'Polish.mp3','forvo')",
    );
    db.execute(
      "INSERT INTO entries VALUES ('polish',NULL,'polish.mp3','forvo')",
    );
    db.execute("INSERT INTO entries VALUES ('New York',NULL,'ny.mp3','forvo')");
    db.execute(
      "INSERT INTO entries VALUES ('London',NULL,'london.mp3','oald')",
    );
    db.execute(
      "INSERT INTO entries VALUES ('london',NULL,'london2.mp3','off')",
    );
    db.execute("INSERT INTO entries VALUES ('猫','ねこ','neko.mp3','nhk16')");
    db.dispose();
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test('capitalized headword finds a lowercase entry', () {
    expect(LocalAudioDb.queryMeta(dbPath, 'Apple', '')?.file, 'apple.mp3');
    expect(LocalAudioDb.queryMeta(dbPath, 'APPLE', 'apple')?.file, 'apple.mp3');
  });

  test('exact case wins over variants (Polish vs polish)', () {
    expect(LocalAudioDb.queryMeta(dbPath, 'Polish', '')?.file, 'Polish.mp3');
    expect(LocalAudioDb.queryMeta(dbPath, 'polish', '')?.file, 'polish.mp3');
    final List<({String file, String source})> all = LocalAudioDb.queryMetaAll(
      dbPath,
      'Polish',
      '',
    );
    expect(all.map((e) => e.file), <String>['Polish.mp3']);
  });

  test('lowercase headword finds a title-cased multi-word entry', () {
    expect(LocalAudioDb.queryMeta(dbPath, 'new york', '')?.file, 'ny.mp3');
  });

  test('a variant is tried when the exact match has no enabled source', () {
    // 原词 london 只有被禁用的 off 来源 → 落到变体 London 的 oald。
    expect(
      LocalAudioDb.queryMeta(
        dbPath,
        'london',
        '',
        order: <String>['oald'],
      )?.file,
      'london.mp3',
    );
  });

  test('caseless scripts keep the single exact query', () {
    expect(LocalAudioDb.expressionCaseCandidates('猫'), <String>['猫']);
    expect(LocalAudioDb.queryMeta(dbPath, '猫', 'ねこ')?.file, 'neko.mp3');
    expect(LocalAudioDb.queryMeta(dbPath, 'banana', ''), isNull);
  });

  test('candidate order: exact, lower, sentence, title, upper', () {
    expect(LocalAudioDb.expressionCaseCandidates('new YORK city'), <String>[
      'new YORK city',
      'new york city',
      'New york city',
      'New York City',
      'NEW YORK CITY',
    ]);
  });
}
