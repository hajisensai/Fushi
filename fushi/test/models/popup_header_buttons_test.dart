import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/popup_header_buttons.dart';
import 'package:fushi_anki/fushi_anki.dart'
    show CardType, MiningRequestOverrides;

/// 拍板台 b1JDe8McbS：查词弹窗词条头按钮排布（顺序 / 三档 / 额外制卡按钮）的存储模型。
void main() {
  List<String> wires(List<PopupHeaderButton> b) => <String>[
    for (final PopupHeaderButton x in b) x.wire,
  ];

  PopupHeaderButtonTier tier(PopupHeaderButtonsConfig c, String slot) =>
      c.tierOf(slot);

  test('出厂排布：wire 名与顺序，常驻只有收藏，其余进「更多」', () {
    final PopupHeaderButtonsConfig d = PopupHeaderButtonsConfig.defaults;
    expect(d.order, <String>[
      'audio',
      'favorite',
      'srs',
      'mine',
      'openAnki',
      'context',
      'copySentence',
      'crossAppAudio',
      'advanced',
      'toc',
      'favoriteSentence',
      'replay',
      'playPause',
      'playFrom',
      'sentenceEdit',
      'find',
      'miningTarget',
    ]);
    expect(d.isDefault, isTrue);
    expect(d.hidden, isEmpty);
    for (final PopupHeaderButton b in PopupHeaderButton.values) {
      expect(
        tier(d, b.wire),
        b.fixed || b == PopupHeaderButton.favorite
            ? PopupHeaderButtonTier.pinned
            : PopupHeaderButtonTier.more,
        reason: b.wire,
      );
    }
    expect(PopupHeaderButtonsConfig.parse(null), d);
    expect(PopupHeaderButtonsConfig.parse(''), d);
    expect(PopupHeaderButtonsConfig.parse('{not json'), d);
    expect(PopupHeaderButtonsConfig.parse('[1,2]'), d);
  });

  test('normalized：丢未知 / 重复槽位，缺的内置按钮插回出厂位置', () {
    final PopupHeaderButtonsConfig c = const PopupHeaderButtonsConfig(
      order: <String>['advanced', 'mine', 'bogus', 'mine', 'audio'],
      hidden: <String>{'favorite', 'bogus'},
    ).normalized();
    // favorite / srs 原本跟在 audio 后面；openAnki 等跟在 mine 后面。
    expect(c.order, <String>[
      'advanced',
      'toc',
      'favoriteSentence',
      'replay',
      'playPause',
      'playFrom',
      'sentenceEdit',
      'find',
      'miningTarget',
      'mine',
      'openAnki',
      'context',
      'copySentence',
      'crossAppAudio',
      'audio',
      'favorite',
      'srs',
    ]);
    expect(c.hidden, <String>{'favorite'});
    expect(c.order.toSet(), wires(PopupHeaderButton.values).toSet());
  });

  test('新增方案插在最后一颗制卡按钮之后；删除方案顺带清掉它的槽位与隐藏', () {
    const PopupMiningScheme kana = PopupMiningScheme(
      id: 'kana',
      label: '假名',
      fieldTemplates: <String, String>{'Expression': '{reading}'},
    );
    const PopupMiningScheme sentence = PopupMiningScheme(
      id: 'sent',
      label: '句子',
      deckName: 'Sentences',
      omitImage: true,
      openAdvanced: true,
    );
    PopupHeaderButtonsConfig c = PopupHeaderButtonsConfig.defaults
        .withScheme(kana)
        .withScheme(sentence);
    expect(c.order.sublist(3, 6), <String>[
      'mine',
      'scheme:kana',
      'scheme:sent',
    ]);
    expect(c.isDefault, isFalse);

    expect(
      tier(c, 'scheme:kana'),
      PopupHeaderButtonTier.more,
      reason: '自建制卡按钮默认进「更多」',
    );

    c = c
        .withTier('scheme:kana', PopupHeaderButtonTier.hidden)
        .withTier('scheme:sent', PopupHeaderButtonTier.pinned);
    expect(c.hidden, <String>{'scheme:kana'});
    c = c.withoutScheme('kana').withoutScheme('sent');
    expect(c.order.any((String s) => s.startsWith('scheme:')), isFalse);
    expect(c.hidden, isEmpty);
    expect(c.pinned, <String>{'favorite'});
    c = c.withScheme(sentence);
    expect(c.schemes.single.id, 'sent');
  });

  test('三档之前的存储：顺序、已隐藏的、自建方案原样保留，常驻按出厂，新增的进「更多」', () {
    final PopupHeaderButtonsConfig old = PopupHeaderButtonsConfig.parse(
      jsonEncode(<String, Object?>{
        'order': <String>[
          'mine',
          'scheme:kana',
          'favorite',
          'audio',
          'srs',
          'openAnki',
          'context',
          'copySentence',
          'crossAppAudio',
          'advanced',
          'toc',
        ],
        'hidden': <String>['srs', 'audio', 'copySentence'],
        'schemes': <Object?>[
          <String, Object?>{'id': 'kana', 'label': '假名'},
        ],
      }),
    );
    expect(old.order.sublist(0, 11), <String>[
      'mine',
      'scheme:kana',
      'favorite',
      'audio',
      'srs',
      'openAnki',
      'context',
      'copySentence',
      'crossAppAudio',
      'advanced',
      'toc',
    ]);
    expect(old.schemes.single.label, '假名');
    expect(old.hidden, <String>{'srs', 'audio', 'copySentence'});
    expect(tier(old, 'audio'), PopupHeaderButtonTier.hidden);
    expect(tier(old, 'favorite'), PopupHeaderButtonTier.pinned);
    expect(tier(old, 'advanced'), PopupHeaderButtonTier.more);
    expect(tier(old, 'replay'), PopupHeaderButtonTier.more);
    // 落库一次就带上 pinned，再读回不变。
    expect(PopupHeaderButtonsConfig.parse(old.encode()), old);
  });

  test('用户把出厂常驻的收藏收进「更多」后，读回仍在「更多」', () {
    final PopupHeaderButtonsConfig c = PopupHeaderButtonsConfig.defaults
        .withTier('favorite', PopupHeaderButtonTier.more);
    expect(c.isDefault, isFalse);
    expect(
      tier(PopupHeaderButtonsConfig.parse(c.encode()), 'favorite'),
      PopupHeaderButtonTier.more,
    );
  });

  test('固定的与原句加减不能放进它们没有的档', () {
    expect(PopupHeaderButtonsConfig.tiersFor('mine'), <PopupHeaderButtonTier>[
      PopupHeaderButtonTier.pinned,
    ]);
    expect(
      PopupHeaderButtonsConfig.tiersFor('context'),
      <PopupHeaderButtonTier>[
        PopupHeaderButtonTier.more,
        PopupHeaderButtonTier.hidden,
      ],
    );
    expect(
      PopupHeaderButtonsConfig.tiersFor('replay'),
      PopupHeaderButtonTier.values,
    );
    final PopupHeaderButtonsConfig c = PopupHeaderButtonsConfig.defaults
        .withTier('context', PopupHeaderButtonTier.pinned);
    expect(tier(c, 'context'), PopupHeaderButtonTier.more);
    // 早先隐藏了制卡的用户能放回来。
    expect(
      tier(
        const PopupHeaderButtonsConfig(
          order: <String>[],
          hidden: <String>{'mine'},
        ).normalized().withTier('mine', PopupHeaderButtonTier.pinned),
        'mine',
      ),
      PopupHeaderButtonTier.pinned,
    );
  });

  test('toPopupJson 带上隐藏与常驻两个集合', () {
    final Map<String, Object?> js = PopupHeaderButtonsConfig.defaults
        .withTier('replay', PopupHeaderButtonTier.pinned)
        .withTier('toc', PopupHeaderButtonTier.hidden)
        .toPopupJson();
    expect(js['hidden'], <String>['toc']);
    expect(js['pinned'], <String>['favorite', 'replay']);
  });

  test('withScheme 按 id 替换而不是追加', () {
    const PopupMiningScheme a = PopupMiningScheme(id: 'x', label: 'A');
    final PopupHeaderButtonsConfig c = PopupHeaderButtonsConfig.defaults
        .withScheme(a)
        .withScheme(a.copyWith(label: 'B'));
    expect(c.schemes.single.label, 'B');
    expect(
      c.order.where((String s) => s == 'scheme:x').length,
      1,
      reason: '替换不能多出一个槽位',
    );
  });

  test('moved 按最终下标移动', () {
    final PopupHeaderButtonsConfig c = PopupHeaderButtonsConfig.defaults.moved(
      8,
      0,
    );
    expect(c.order.first, 'advanced');
    expect(c.order[4], 'mine');
  });

  test('encode / parse 往返，坏方案逐个丢弃', () {
    final PopupHeaderButtonsConfig c = PopupHeaderButtonsConfig.defaults
        .withScheme(
          const PopupMiningScheme(
            id: 'kana',
            label: '假名',
            deckName: 'Kana',
            noteTypeName: 'Kana card',
            fieldTemplates: <String, String>{
              'Expression': '{reading}',
              'Hint': '',
            },
            omitAudio: true,
          ),
        )
        .withTier('favorite', PopupHeaderButtonTier.hidden)
        .withTier('advanced', PopupHeaderButtonTier.pinned)
        .moved(0, 2);
    expect(PopupHeaderButtonsConfig.parse(c.encode()), c);
    expect(
      PopupHeaderButtonsConfig.parse(c.encode()).schemes.single.noteTypeName,
      'Kana card',
    );
    expect(
      c.schemes.single.overrides.noteTypeName,
      'Kana card',
      reason: '方案的笔记类型随单次制卡覆盖项走',
    );

    final Map<String, Object?> raw = c.toJson();
    raw['schemes'] = <Object?>[
      ...(raw['schemes']! as List<Object?>),
      <String, Object?>{'label': 'no id'},
      42,
    ];
    final PopupHeaderButtonsConfig back = PopupHeaderButtonsConfig.parse(
      jsonEncode(raw),
    );
    expect(back.schemes.length, 1);
  });

  test('卡型：wire 名往返、随覆盖项走、清除回到跟随设置；认不出的卡型 = 跟随设置', () {
    const PopupMiningScheme audio = PopupMiningScheme(
      id: 'audio',
      label: '听力',
      cardType: CardType.wordAndSentence,
    );
    final Map<String, Object?> json = audio.toJson();
    expect(json['cardType'], 'word-and-sentence');
    final PopupMiningScheme? back = PopupMiningScheme.fromJson(
      jsonDecode(jsonEncode(json)),
    );
    expect(back, audio);
    expect(back!.cardType, CardType.wordAndSentence);
    expect(audio.overrides.cardType, CardType.wordAndSentence);
    // 覆盖项经弹窗 JSON 往返（popup.js 原样带回）后卡型还在。
    expect(
      MiningRequestOverrides.fromJson(
        jsonDecode(jsonEncode(audio.overrides.toJson())),
      ).cardType,
      CardType.wordAndSentence,
    );
    expect(audio.copyWith(cardType: CardType.audio).cardType, CardType.audio);
    expect(audio.copyWith(label: 'x').cardType, CardType.wordAndSentence);
    final PopupMiningScheme cleared = audio.copyWith(clearCardType: true);
    expect(cleared.cardType, isNull);
    expect(cleared.toJson().containsKey('cardType'), isFalse);
    expect(cleared == audio, isFalse);
    expect(
      PopupMiningScheme.fromJson(<String, Object?>{
        'id': 'x',
        'label': 'X',
        'cardType': 'hologram',
      })!.cardType,
      isNull,
    );
  });

  test('点按先打开高级制卡：随方案下发给弹窗；按槽位取回方案的覆盖项', () {
    final PopupHeaderButtonsConfig c = PopupHeaderButtonsConfig.defaults
        .withScheme(
          const PopupMiningScheme(
            id: 'quiet',
            label: 'Q',
            omitAudio: true,
            openAdvanced: true,
          ),
        );
    expect(c.toPopupJson()['schemes'], <String, Object?>{
      'scheme:quiet': <String, Object?>{
        'label': 'Q',
        'overrides': <String, Object?>{'omitAudio': true},
        'openAdvanced': true,
      },
    });
    expect(c.overridesForSlot('scheme:quiet')?.omitAudio, isTrue);
    expect(c.overridesForSlot('mine'), isNull);
    expect(c.overridesForSlot('scheme:gone'), isNull);
  });

  test('toPopupJson：方案按槽位给出按钮名与单次制卡覆盖项', () {
    final PopupHeaderButtonsConfig c = PopupHeaderButtonsConfig.defaults
        .withScheme(
          const PopupMiningScheme(
            id: 'kana',
            label: '假名',
            fieldTemplates: <String, String>{'Expression': '{reading}'},
            omitImage: true,
          ),
        );
    final Map<String, Object?> js = c.toPopupJson();
    expect(js['order'], c.order);
    expect(js['schemes'], <String, Object?>{
      'scheme:kana': <String, Object?>{
        'label': '假名',
        'overrides': <String, Object?>{
          'omitImage': true,
          'fieldTemplates': <String, String>{'Expression': '{reading}'},
        },
      },
    });
  });

  test('toPopupJson：给了 detailsOf 才带提示详情（关了详情就没有）', () {
    final PopupHeaderButtonsConfig c = PopupHeaderButtonsConfig.defaults
        .withScheme(
          const PopupMiningScheme(
            id: 'audio',
            label: 'Audio',
            cardType: CardType.audio,
          ),
        )
        .withScheme(const PopupMiningScheme(id: 'plain', label: 'Plain'));
    final Map<String, Object?> schemes =
        c.toPopupJson(
              detailsOf: (PopupMiningScheme s) => <String, Object?>{
                'rows': <Object?>[s.label],
              },
            )['schemes']!
            as Map<String, Object?>;
    expect(
      (schemes['scheme:audio']! as Map<String, Object?>)['details'],
      <String, Object?>{
        'rows': <Object?>['Audio'],
      },
    );
    expect(
      ((c.toPopupJson()['schemes']! as Map<String, Object?>)['scheme:audio']!
              as Map<String, Object?>)
          .containsKey('details'),
      isFalse,
    );
  });
}
