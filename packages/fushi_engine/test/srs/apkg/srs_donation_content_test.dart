// 捐赠内容（卡片的词 + 查词事件；docs/specs/2026-12-11-srs-rwkv-content-lookup.md「C」）：明文的列存格式、
// 与 `.revlog` 同一套卡 id 映射、两类黑名单、相对时间换算，以及导出时只落 age 密文。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_anki/fushi_anki_core.dart' show FushiFieldRole;
import 'package:fushi_engine/srs/apkg/srs_apkg_export.dart';
import 'package:fushi_engine/srs/apkg/srs_donation_content.dart';
import 'package:fushi_engine/srs/apkg/srs_donation_export.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

import 'apkg_test_support.dart';
import 'revlog_dataset_decoder.dart';

const String kProfile = '01928c3e-0000-7000-8000-000000000002';

/// age 规范示例里的 X25519 收件人（合法公钥；测试只验证「加密成功、只落密文」，不解密）。
const String kTestRecipient =
    'age1ql3z7hjy54pw3hyww5ayyfg7zqgvc7w3j2elw8zmrj2kg5sfn9aqmcac8p';

String _uuid(int n) =>
    '01928c3e-0000-7000-8000-${n.toRadixString(16).padLeft(12, '0')}';

Map<String, Object?> _gunzipJson(Uint8List b) =>
    jsonDecode(utf8.decode(gzip.decode(b))) as Map<String, Object?>;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('黑名单② 与文字种类', () {
    test('格式确定的私密信息', () {
      for (final String s in <String>[
        'foo.bar@example.co.jp',
        'ｍｅ＠ｅｘａｍｐｌｅ．ｃｏｍ',
        'https://example.com/a',
        'see http://x.y',
        'www.example.org',
        '090-1234-5678',
        '03 1234 5678',
        '(03) 1234-5678',
        '(03)1234-5678',
        '+81 90 1234 5678',
        '０９０ー１２３４ー５６７８',
        '電話 0120-123-456 まで',
      ]) {
        expect(srsDonationTextIsPrivate(s), isTrue, reason: s);
      }
      for (final String s in <String>[
        '',
        '食べる',
        'たべる',
        'メール',
        '2024-12-11',
        '978-4-06-123456-7',
        '10-20',
        '09012345678',
        'C++',
        'a@b',
        '第3-4章',
      ]) {
        expect(srsDonationTextIsPrivate(s), isFalse, reason: s);
      }
    });

    test('文字种类位掩码', () {
      expect(srsDonationScriptsOf(''), 0);
      expect(
        srsDonationScriptsOf('食べる'),
        SrsDonationScript.kanji | SrsDonationScript.hiragana,
      );
      expect(srsDonationScriptsOf('人々'), SrsDonationScript.kanji);
      expect(srsDonationScriptsOf('コーヒー'), SrsDonationScript.katakana);
      expect(srsDonationScriptsOf('ｺｰﾋｰ'), SrsDonationScript.katakana);
      expect(
        srsDonationScriptsOf('Tシャツ'),
        SrsDonationScript.latin | SrsDonationScript.katakana,
      );
      expect(
        srsDonationScriptsOf('café 2'),
        SrsDonationScript.latin |
            SrsDonationScript.other |
            SrsDonationScript.digit,
      );
      expect(srsDonationScriptsOf('３０'), SrsDonationScript.digit);
      expect(srsDonationScriptsOf('！'), SrsDonationScript.other);
    });
  });

  group('导出', () {
    late int t;
    late SrsDbStore s;
    late Directory tmp;
    late String privateDeck;
    late String subDeck;
    late String eatCard;
    late String seeCard;
    late String kanjiCard;
    late String mailCard;
    late String unreviewedCard;

    String lapisField(String k) => srsLapisFieldId(kProfile, k);
    String fushiField(String k) => srsFushiCardFieldId(kProfile, k);

    Future<String> note(
      String typeId,
      Map<String, String> fields, {
      String? deckId,
    }) async {
      final String n = await s.createNote(
        noteTypeId: typeId,
        deckId: deckId,
        fieldsById: fields,
      );
      return (await s.cardsOfNote(n)).single.id;
    }

    setUp(() async {
      t = DateTime.utc(2026, 10, 1, 12).millisecondsSinceEpoch;
      tmp = Directory.systemTemp.createTempSync('don_content_');
      s = await openTestStore(
        profileUid: kProfile,
        deviceId: 'a',
        now: () => t,
        localOffsetMin: () => 540,
      );
      privateDeck = await s.createDeck('Private Stuff');
      subDeck = await s.createDeck('Secret Sub', parentId: privateDeck);
      eatCard = await note(s.lapisNoteTypeId, <String, String>{
        lapisField('Expression'): '食べる',
        lapisField('ExpressionReading'): 'たべる',
        lapisField('MainDefinition'): 'to eat (secret)',
      }, deckId: subDeck);
      seeCard = await note(s.fushiCardNoteTypeId, <String, String>{
        fushiField(FushiFieldRole.term.fushiCardName): '見る',
        fushiField(FushiFieldRole.termReading.fushiCardName): 'みる',
        fushiField(FushiFieldRole.sentence.fushiCardName): '秘密の例文を見る。',
      });
      kanjiCard = await note(s.lapisNoteTypeId, <String, String>{
        lapisField('Expression'): '<b>漢字[かんじ]</b>',
        lapisField('ExpressionReading'): 'かんじ',
      });
      mailCard = await note(s.lapisNoteTypeId, <String, String>{
        lapisField('Expression'): 'me@example.com',
      });
      unreviewedCard = await note(s.lapisNoteTypeId, <String, String>{
        lapisField('Expression'): '未習',
      });
      for (final String c in <String>[eatCard, seeCard, kanjiCard, mailCard]) {
        t += 60000;
        await s.answer(c, 3);
      }
      t += 3 * 86400000;
    });

    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } on FileSystemException {
        // 句柄晚释放。
      }
    });

    Future<SrsLookupEvent> lookup(
      int n,
      int atMs,
      String headword,
      String reading, {
      SrsLookupSource source = SrsLookupSource.reader,
      SrsLookupKeySource keySource = SrsLookupKeySource.jmdict,
      int dwellMs = 0,
      String? cardId,
      List<SrsLookupKey> candidates = const <SrsLookupKey>[],
    }) async {
      final SrsLookupEvent e = SrsLookupEvent(
        id: _uuid(n),
        atMs: atMs,
        headword: headword,
        reading: reading,
        keySource: keySource,
        source: source,
        dwellMs: dwellMs,
        cardId: cardId,
        candidates: candidates,
      );
      expect(await s.recordLookup(e), isTrue);
      return e;
    }

    test('卡：与 .revlog 同一套 id、同序；词取单词字段；两类黑名单', () async {
      final SrsRevlogDatasetExport export = await buildSrsRevlogDataset(s);
      final Map<String, Object?> j = _gunzipJson(
        await buildSrsDonationContent(
          store: s,
          export: export,
          excludedDeckIds: <String>[privateDeck, 'gone-deck'],
          appVersion: '3.4.0+9',
          exportedAtMs: 123,
        ),
      );
      expect(j['format'], srsDonationContentFormat);
      expect(j['version'], srsDonationContentVersion);
      expect(j['appVersion'], '3.4.0+9');
      expect(j['exportedAt'], 123);
      expect(j['nextDayAt'], export.dataset.nextDayAt);
      expect(j['utcOffsetMin'], 540);
      expect(j['rolloverHour'], export.rolloverHour);
      expect(j['kindNames'], <String>['word', 'private', 'none', 'excluded']);
      expect(j['keySrcNames'], <String>['jmdict', 'local']);
      expect(j['sourceNames'], <String>[
        'reader',
        'video',
        'galgame',
        'global',
        'srs_review',
        'other',
      ]);

      final Map<String, Object?> cards = j['cards']! as Map<String, Object?>;
      final List<Object?> ids = cards['id']! as List<Object?>;
      // 同一套 id、同序：与编码出的 .revlog 的 cards 逐行相同（没复习过的卡不在里面）。
      final DecodedDataset d = decodeRevlogDataset(export.dataset.encode());
      expect(ids, <int>[for (final Map<int, int> c in d.cards) c[1]!]);
      expect(ids, hasLength(4));
      expect(ids, isNot(contains(SrsIds.ankiNumericId(unreviewedCard))));
      for (final String col in <String>[
        'kind',
        'headword',
        'reading',
        'chars',
        'scripts',
      ]) {
        expect(cards[col], hasLength(ids.length), reason: col);
      }

      Map<String, Object?> row(String cardId) {
        final int i = ids.indexOf(SrsIds.ankiNumericId(cardId));
        expect(i, isNonNegative, reason: cardId);
        return <String, Object?>{
          for (final String col in <String>[
            'kind',
            'headword',
            'reading',
            'chars',
            'scripts',
          ])
            col: (cards[col]! as List<Object?>)[i],
        };
      }

      // 黑名单①：排除的牌组的子牌组里的卡，除 id 外全为 null。
      expect(row(eatCard), <String, Object?>{
        'kind': SrsDonationContentKind.excluded.index,
        'headword': null,
        'reading': null,
        'chars': null,
        'scripts': null,
      });
      expect(row(seeCard), <String, Object?>{
        'kind': SrsDonationContentKind.word.index,
        'headword': '見る',
        'reading': 'みる',
        'chars': 2,
        'scripts': SrsDonationScript.kanji | SrsDonationScript.hiragana,
      });
      // 词是内核算好的单词键：去 HTML 与注音括号。
      expect(row(kanjiCard), <String, Object?>{
        'kind': SrsDonationContentKind.word.index,
        'headword': '漢字',
        'reading': 'かんじ',
        'chars': 2,
        'scripts': SrsDonationScript.kanji,
      });
      // 黑名单②：只传属性。
      final Map<String, Object?> mail = row(mailCard);
      expect(mail['kind'], SrsDonationContentKind.private.index);
      expect(mail['headword'], isNull);
      expect(mail['reading'], isNull);
      expect(mail['chars'], 'me@example.com'.length);
      expect(
        mail['scripts'],
        SrsDonationScript.latin | SrsDonationScript.other,
      );
      // 卡片其它字段一律不碰。
      final String text = jsonEncode(j);
      expect(text, isNot(contains('secret')));
      expect(text, isNot(contains('秘密')));
      expect(text, isNot(contains('食べる')));
    });

    test('查词：全部事件、相对时间、卡 id 映射、候选与黑名单', () async {
      final SrsRevlogDatasetExport pre = await buildSrsRevlogDataset(s);
      final int base = pre.dataset.nextDayAt * 1000;
      // 时刻故意打乱写入：读出按 (时刻, 事件 ID)。
      final SrsLookupEvent last = await lookup(
        3,
        base - 1,
        '見る',
        'みる',
        source: SrsLookupSource.srsReview,
        keySource: SrsLookupKeySource.local,
        dwellMs: 999999,
        cardId: seeCard,
        candidates: const <SrsLookupKey>[
          (headword: '観る', reading: 'みる'),
          (headword: 'https://evil.example/x', reading: ''),
          (headword: '診る', reading: ''),
        ],
      );
      final SrsLookupEvent early = await lookup(
        1,
        base - 40 * 86400000 + 3600000,
        '食べる',
        'たべる',
        dwellMs: 5200,
        cardId: eatCard,
      );
      final SrsLookupEvent mid = await lookup(
        2,
        base - 40 * 86400000 + 3612000,
        '090-1234-5678',
        '',
        source: SrsLookupSource.galgame,
      );
      final SrsLookupEvent orphan = await lookup(
        4,
        base + 5,
        '鯨',
        'くじら',
        source: SrsLookupSource.video,
        cardId: unreviewedCard,
      );

      final SrsRevlogDatasetExport export = await buildSrsRevlogDataset(s);
      expect(export.dataset.nextDayAt, pre.dataset.nextDayAt);
      final Map<String, Object?> j = _gunzipJson(
        await buildSrsDonationContent(
          store: s,
          export: export,
          excludedDeckIds: <String>[privateDeck],
          appVersion: '1',
          exportedAtMs: 0,
        ),
      );
      final Map<String, Object?> l = j['lookups']! as Map<String, Object?>;
      List<Object?> col(String name) => l[name]! as List<Object?>;
      for (final String c in <String>[
        'day',
        'msInDay',
        'kind',
        'headword',
        'reading',
        'chars',
        'scripts',
        'keySrc',
        'source',
        'dwellMs',
        'cardId',
        'candidates',
      ]) {
        expect(col(c), hasLength(4), reason: c);
      }
      // 相对时间：day * 86400000 + msInDay 还原出绝对时刻，0 ≤ msInDay < 一天；顺序是时刻升序。
      final List<int> at = <int>[
        for (int i = 0; i < 4; i++)
          base +
              (col('day')[i]! as int) * 86400000 +
              (col('msInDay')[i]! as int),
      ];
      expect(at, <int>[early.atMs, mid.atMs, last.atMs, orphan.atMs]);
      for (final Object? m in col('msInDay')) {
        expect(m! as int, inInclusiveRange(0, 86399999));
      }
      expect(col('day'), <int>[-40, -40, -1, 0]);
      expect(col('msInDay'), <int>[3600000, 3612000, 86399999, 5]);

      // 食べる关联到被排除牌组里的卡：词不出设备，只留时刻 / 来源 / 停留。
      expect(col('kind'), <int>[
        SrsDonationContentKind.excluded.index,
        SrsDonationContentKind.private.index,
        SrsDonationContentKind.word.index,
        SrsDonationContentKind.word.index,
      ]);
      expect(col('headword'), <String?>[null, null, '見る', '鯨']);
      expect(col('reading'), <String?>[null, null, 'みる', 'くじら']);
      expect(col('chars'), <int?>[null, 13, 2, 1]);
      expect(col('scripts')[0], isNull);
      expect(col('keySrc'), <int?>[null, 0, 1, 0]);
      expect(col('source'), <int>[0, 2, 4, 1]);
      // 停留原值不截断。
      expect(col('dwellMs'), <int>[5200, 0, 999999, 0]);
      // 卡被排除（食べる）/ 不在 .revlog 里（没复习过）时为 null；其余换成同一套数字 id。
      expect(col('cardId'), <int?>[
        null,
        null,
        SrsIds.ankiNumericId(seeCard),
        null,
      ]);
      // 候选：私密的那个丢掉，空读音写 null。
      expect(col('candidates'), <Object?>[
        null,
        null,
        <Object?>[
          <Object?>['観る', 'みる'],
          <Object?>['診る', null],
        ],
        null,
      ]);
      final String text = jsonEncode(j);
      expect(text, isNot(contains(_uuid(1))), reason: '不含事件 ID');
      expect(text, isNot(contains('evil')));
      expect(text, isNot(contains('食べる')), reason: '排除牌组的词不出设备');
    });

    test('查词：词键等于被排除的词（片假名 / 读音未知也算，含没复习过的卡）一律藏起来，候选里也丢掉', () async {
      // 被排除牌组里一张从没复习过的卡：不在 .revlog 里，它的词照样不出设备。
      final String hiddenNew = await note(s.lapisNoteTypeId, <String, String>{
        lapisField('Expression'): '内緒',
        lapisField('ExpressionReading'): 'ないしょ',
      }, deckId: privateDeck);
      final int base =
          (await buildSrsRevlogDataset(s)).dataset.nextDayAt * 1000;
      // 0：没关联卡，词头同、读音片假名 → 命中（平片假名不计）。
      await lookup(1, base - 100, '食べる', 'タベル', dwellMs: 11);
      // 1：读音未知 → 同词头即命中。
      await lookup(2, base - 90, '食べる', '', source: SrsLookupSource.video);
      // 2：没复习过的被排除卡的词（没关联卡）。
      await lookup(3, base - 80, '内緒', 'ないしょ');
      // 3：关联到没复习过的被排除卡。
      await lookup(4, base - 70, '秘話', 'ひわ', cardId: hiddenNew);
      // 4：同词头不同读音是另一个词：照常。
      await lookup(5, base - 60, '食べる', 'くべる');
      // 5：普通查词，候选里等于被排除的词的丢掉（全角 / 大小写不计）。
      await lookup(
        6,
        base - 50,
        '見る',
        'みる',
        cardId: seeCard,
        candidates: const <SrsLookupKey>[
          (headword: '食べる', reading: 'たべる'),
          (headword: '観る', reading: 'みる'),
          (headword: '内緒', reading: ''),
        ],
      );
      final Map<String, Object?> j = _gunzipJson(
        await buildSrsDonationContent(
          store: s,
          export: await buildSrsRevlogDataset(s),
          excludedDeckIds: <String>[privateDeck],
          appVersion: '1',
          exportedAtMs: 0,
        ),
      );
      final Map<String, Object?> l = j['lookups']! as Map<String, Object?>;
      List<Object?> col(String name) => l[name]! as List<Object?>;
      final int ex = SrsDonationContentKind.excluded.index;
      final int word = SrsDonationContentKind.word.index;
      expect(col('kind'), <int>[ex, ex, ex, ex, word, word]);
      expect(col('headword'), <String?>[null, null, null, null, '食べる', '見る']);
      expect(col('reading'), <String?>[null, null, null, null, 'くべる', 'みる']);
      for (final String c in <String>['chars', 'scripts', 'keySrc', 'cardId']) {
        expect(col(c).take(4), everyElement(isNull), reason: c);
      }
      // 只留时刻、来源、停留。
      expect(col('day').take(4), everyElement(-1));
      expect(col('source').take(2), <int>[0, 1]);
      expect(col('dwellMs').first, 11);
      expect(col('cardId')[5], SrsIds.ankiNumericId(seeCard));
      expect(col('candidates'), <Object?>[
        null,
        null,
        null,
        null,
        null,
        <Object?>[
          <Object?>['観る', 'みる'],
        ],
      ]);
      final String text = jsonEncode(j);
      expect(text, isNot(contains('内緒')));
      expect(text, isNot(contains('秘話')));
      expect(text, isNot(contains('タベル')));
    });

    test('词键折叠：全角转半角、小写、片假名转平假名、去空白', () {
      expect(srsDonationWordKeyFold('ＡＢｃ　タベル '), 'abcたべる');
      expect(srsDonationWordKeyFold(''), '');
    });

    test('导出只落 age 密文；没有内容请求时不写内容文件；收件人非法不留文件', () async {
      await lookup(1, t - 1000, '見る', 'みる', cardId: seeCard);
      String p(String n) => '${tmp.path}${Platform.pathSeparator}$n';

      await exportSrsDonationFile(
        store: s,
        file: File(p('a.revlog')),
        extrasFile: File(p('a.extras')),
        appVersion: '1',
      );
      expect(File(p('a.content.age')).existsSync(), isFalse);

      final SrsDonationCounts counts = await exportSrsDonationFile(
        store: s,
        file: File(p('b.revlog')),
        extrasFile: File(p('b.extras')),
        appVersion: '1',
        content: SrsDonationContentRequest(
          path: p('b.content.age'),
          recipient: kTestRecipient,
          excludedDeckIds: <String>[privateDeck],
        ),
      );
      expect(counts.cardCount, 4);
      final Uint8List sealed = File(p('b.content.age')).readAsBytesSync();
      expect(
        utf8.decode(sealed.sublist(0, 22), allowMalformed: true),
        'age-encryption.org/v1\n',
      );
      expect(File(p('b.content.age.part')).existsSync(), isFalse);
      // 只有密文：明文里的词不在文件里，也不是 gzip。
      expect(sealed[0] == 0x1f && sealed[1] == 0x8b, isFalse);
      expect(latin1.decode(sealed, allowInvalid: true).contains('見る'), isFalse);
      expect(utf8.decode(sealed, allowMalformed: true).contains('見る'), isFalse);

      await expectLater(
        exportSrsDonationFile(
          store: s,
          file: File(p('c.revlog')),
          extrasFile: File(p('c.extras')),
          appVersion: '1',
          content: SrsDonationContentRequest(
            path: p('c.content.age'),
            recipient: 'AGE-SECRET-KEY-1NOTARECIPIENT',
          ),
        ),
        throwsA(isA<SrsAgeRecipientException>()),
      );
      expect(File(p('c.content.age')).existsSync(), isFalse);
      expect(File(p('c.content.age.part')).existsSync(), isFalse);
    });

    test('后台 isolate 导出同样带上内容文件', () async {
      String p(String n) => '${tmp.path}${Platform.pathSeparator}$n';
      await exportSrsDonationFileInBackground(
        store: s,
        file: File(p('bg.revlog')),
        extrasFile: File(p('bg.extras')),
        appVersion: '1',
        content: SrsDonationContentRequest(
          path: p('bg.content.age'),
          recipient: kTestRecipient,
        ),
      );
      expect(
        File(p('bg.content.age')).readAsBytesSync().sublist(0, 21),
        utf8.encode('age-encryption.org/v1'),
      );
    });

    test('FfiFsrsEngine.ageEncrypt：每次密文不同，收件人非法抛 SrsAgeRecipientException', () {
      final Uint8List plain = Uint8List.fromList(utf8.encode('x' * 100000));
      final Uint8List a = FfiFsrsEngine.ageEncrypt(kTestRecipient, plain);
      final Uint8List b = FfiFsrsEngine.ageEncrypt(' $kTestRecipient\n', plain);
      expect(a.length, greaterThan(plain.length));
      expect(a, isNot(equals(b)));
      expect(
        FfiFsrsEngine.ageEncrypt(kTestRecipient, Uint8List(0)).sublist(0, 21),
        utf8.encode('age-encryption.org/v1'),
      );
      expect(
        () => FfiFsrsEngine.ageEncrypt('age1nope', plain),
        throwsA(isA<SrsAgeRecipientException>()),
      );
    });
  });
}
