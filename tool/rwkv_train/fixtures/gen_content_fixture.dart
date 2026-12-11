// Generates tool/rwkv_train/fixtures/content_fixture.age with the REAL Dart exporter path
// (buildSrsDonationContent + FfiFsrsEngine.ageEncrypt) for a throwaway recipient. Run ONCE; the output is
// committed and read by tests/test_content_interop.py. Reproduce from the repo root:
//
//   age-keygen | grep -v '^#' > tool/rwkv_train/fixtures/fixture_identity.txt   # age >= 1.4: post-quantum by default
//   dart --packages=.dart_tool/package_config.json run tool/rwkv_train/fixtures/gen_content_fixture.dart \
//     "$(age-keygen -y tool/rwkv_train/fixtures/fixture_identity.txt)" tool/rwkv_train/fixtures/content_fixture.age
//
// The recipient must be a post-quantum `age1pq1...` key (the kernel refuses X25519). Card ids come from the export's
// random per-device mapping, so they change on every regeneration; update the constants in the interop test.
//
// (needs the native fushi_fsrs library; FUSHI_FSRS_LIB may point at it). Expected rows are hand-written constants
// in tests/test_content_interop.py (derived from the input data below, not read back from the output).
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/srs/apkg/srs_apkg_export.dart';
import 'package:fushi_engine/srs/apkg/srs_donation_content.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';
import 'package:fushi_srs/fushi_srs.dart';

import 'package:fushi_engine/srs/srs_storage.dart';

import '../../../packages/fushi_engine/test/srs/apkg/apkg_test_support.dart'
    show FakeFsrsEngine;

const String kProfile = '01928c3e-0000-7000-8000-000000000002';

String _uuid(int n) =>
    '01928c3e-0000-7000-8000-${n.toRadixString(16).padLeft(12, '0')}';

Future<void> main(List<String> args) async {
  final String recipient = args[0];
  final String outPath = args[1];
  int t = DateTime.utc(2026, 10, 1, 12).millisecondsSinceEpoch;
  final Directory dir = Directory.systemTemp.createTempSync('rwkv_fixture_');
  final SrsStorage storage = await SrsStorage.open(directory: dir.path);
  final SrsDbStore s = await SrsDbStore.open(
    core: storage.core,
    profileUid: kProfile,
    deviceId: 'a',
    engine: const FakeFsrsEngine(),
    trustedClock: SrsTrustedClock(wallClockMs: () => t, bootClockMs: () => t),
    fallbackRolloverHour: () => 4,
    localOffsetMin: () => 540,
  );
  String lapis(String k) => srsLapisFieldId(kProfile, k);
  Future<String> note(Map<String, String> fields, {String? deckId}) async {
    final String n = await s.createNote(
      noteTypeId: s.lapisNoteTypeId,
      deckId: deckId,
      fieldsById: fields,
    );
    return (await s.cardsOfNote(n)).single.id;
  }

  final String eat = await note(<String, String>{
    lapis('Expression'): '食べる',
    lapis('ExpressionReading'): 'たべる',
  });
  final String mail = await note(<String, String>{
    lapis('Expression'): 'me@example.com',
  });
  final String secretDeck = await s.createDeck('Secret');
  final String secret = await note(<String, String>{
    lapis('Expression'): '秘密',
    lapis('ExpressionReading'): 'ひみつ',
  }, deckId: secretDeck);
  for (final String c in <String>[eat, mail, secret]) {
    t += 60000;
    await s.answer(c, 3);
  }
  t += 3 * 86400000;
  final int base = t;
  int n = 0;
  Future<void> lookup(
    int atMs,
    String hw,
    String rd,
    SrsLookupSource src, {
    String? cardId,
    int dwell = 0,
  }) async {
    await s.recordLookup(
      SrsLookupEvent(
        id: _uuid(++n),
        atMs: atMs,
        headword: hw,
        reading: rd,
        keySource: SrsLookupKeySource.jmdict,
        source: src,
        dwellMs: dwell,
        cardId: cardId,
        candidates: const <SrsLookupKey>[],
      ),
    );
  }

  await lookup(base + 1000, '食べる', 'たべる', SrsLookupSource.reader, dwell: 2500);
  await lookup(base + 2000, '猫', 'ねこ', SrsLookupSource.video, cardId: eat);
  await lookup(
    base + 3000,
    '食べる',
    'たべる',
    SrsLookupSource.srsReview,
    dwell: 700,
  );
  await lookup(base + 4000, 'me@example.com', '', SrsLookupSource.reader);
  // same word key as the card in the excluded deck -> exported as an `excluded` row
  await lookup(base + 5000, '秘密', 'ひみつ', SrsLookupSource.galgame, dwell: 900);

  final SrsRevlogDatasetExport export = await buildSrsRevlogDataset(s);
  final Uint8List plain = await buildSrsDonationContent(
    store: s,
    export: export,
    excludedDeckIds: <String>[secretDeck],
    appVersion: '0.0.0+fixture',
    exportedAtMs: 0,
  );
  File(outPath).writeAsBytesSync(FfiFsrsEngine.ageEncrypt(recipient, plain));
  await storage.close();
  try {
    dir.deleteSync(recursive: true);
  } on FileSystemException {
    // handle released late
  }
  stdout.writeln('nextDayAt=${export.dataset.nextDayAt} base=$base');
}
