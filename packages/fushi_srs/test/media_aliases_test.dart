// 笔记类型的媒体别名表（BUG-5618）：SrsMediaAliases 的校验 / 排序 / 截断 / 查找 / 合并，修改键的类别，
// 克隆带上别名表，以及内核物化视图键 `ma` → SrsNoteTypeView.mediaAliases（与 registers.rs
// `media_aliases_materialize_validated_and_sorted` 同一套校验）。
//
// 最后一组要真实原生库（FUSHI_FSRS_LIB，缺省本仓 prebuilt/）；库加载失败直接判红，不 skip。
@TestOn('vm')
library;

import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

const String kP = 'profile-uid';

void main() {
  group('SrsMediaAliases 校验', () {
    test('线格式：只认恰好两个合规名字的项，同一原名后出现的胜出，按原名 UTF-16 序', () {
      final String long = 'x' * (kSrsMediaAliasNameMax + 1);
      final SrsMediaAliases a = SrsMediaAliases.fromWire(<Object?>[
        <Object?>['_z.webp', 'zzzz.webp'],
        <Object?>['_a.webp', 'first.webp'],
        <Object?>['_a.webp', 'aaaa.webp'],
        <Object?>['_b.png'],
        <Object?>['_c.png', 'cccc.png', 'extra'],
        <Object?>['_d.png', 4],
        <Object?>['', 'e.png'],
        <Object?>['_f.png', 'sub/f.png'],
        <Object?>['_g.png', r'g\h.png'],
        <Object?>['_h.png', 'c:h.png'],
        <Object?>['..', 'i.png'],
        <Object?>['_j.png', 'j\u0000.png'],
        <Object?>['_k.png', long],
        <Object?>['é_m.png', 'mmmm.png'],
        <Object?>['_L.png', 'llll.png'],
        'not a pair',
        null,
      ]);
      expect(a.toWire(), <List<String>>[
        <String>['_L.png', 'llll.png'],
        <String>['_a.webp', 'aaaa.webp'],
        <String>['_z.webp', 'zzzz.webp'],
        <String>['é_m.png', 'mmmm.png'],
      ]);
      expect(a.length, 4);
      expect(a.isEmpty, isFalse);
    });

    test('不是列表 / 一对都不剩 = 空表；空表的线格式是 []', () {
      for (final Object? v in <Object?>[
        null,
        'x',
        <String, String>{'_a.png': 'b.png'},
        <Object?>[],
        <Object?>[
          <Object?>['a/b', 'c'],
        ],
      ]) {
        final SrsMediaAliases a = SrsMediaAliases.fromWire(v);
        expect(a, SrsMediaAliases.empty, reason: '$v');
        expect(a.isEmpty, isTrue);
        expect(a.toWire(), isEmpty);
      }
    });

    test('名字规则', () {
      for (final String ok in <String>[
        '_mascot.webp',
        'a',
        '...x',
        'a..b.png',
        '日本語.png',
        'x' * kSrsMediaAliasNameMax,
      ]) {
        expect(srsIsMediaAliasName(ok), isTrue, reason: ok);
      }
      for (final String bad in <String>[
        '',
        '.',
        '..',
        'a/b',
        r'a\b',
        'c:x',
        'tab\there',
        'del\u007f',
        'x' * (kSrsMediaAliasNameMax + 1),
      ]) {
        expect(srsIsMediaAliasName(bad), isFalse, reason: bad);
      }
    });

    test('fromMap 同一套校验', () {
      final SrsMediaAliases a = SrsMediaAliases.fromMap(<String, String>{
        '_b.png': 'bbbb.png',
        '_a.png': 'aaaa.png',
        '_bad.png': '../x.png',
      });
      expect(a.toWire(), <List<String>>[
        <String>['_a.png', 'aaaa.png'],
        <String>['_b.png', 'bbbb.png'],
      ]);
      expect(() => a.asMap['_c.png'] = 'c', throwsUnsupportedError);
    });

    test('对数上限：按原名序留前 kSrsMediaAliasesMaxPairs 对', () {
      String pad(int i) => i.toString().padLeft(5, '0');
      final SrsMediaAliases a = SrsMediaAliases.fromWire(<Object?>[
        for (int i = kSrsMediaAliasesMaxPairs + 4; i >= 0; i--)
          <Object?>['_${pad(i)}.png', '${pad(i)}.png'],
      ]);
      expect(a.length, kSrsMediaAliasesMaxPairs);
      expect(a.toWire().first, <String>['_00000.png', '00000.png']);
      expect(a.toWire().last, <String>[
        '_${pad(kSrsMediaAliasesMaxPairs - 1)}.png',
        '${pad(kSrsMediaAliasesMaxPairs - 1)}.png',
      ]);
    });

    test('字节上限：放得下的前缀之后一对都不要', () {
      const int perPair = 400;
      const int fit = kSrsMediaAliasesMaxBytes ~/ perPair;
      final SrsMediaAliases a = SrsMediaAliases.fromWire(<Object?>[
        for (int i = 0; i < fit + 3; i++)
          <Object?>[
            '_${i.toString().padLeft(4, '0')}${'o' * 195}',
            '${i.toString().padLeft(4, '0')}${'s' * 196}',
          ],
      ]);
      expect(a.length, fit);
    });
  });

  group('SrsMediaAliases 查找与截断优先', () {
    final SrsMediaAliases a = SrsMediaAliases.fromMap(<String, String>{
      '_Mascot.webp': 'aaaa.webp',
      '_mascot.WEBP': 'bbbb.webp',
      '_bg.png': 'cccc.png',
      '_É.png': 'dddd.png',
    });

    test('精确匹配优先，其次只按 ASCII 不分大小写；没有 = null', () {
      expect(a.storedNameOf('_Mascot.webp'), 'aaaa.webp');
      expect(a.storedNameOf('_mascot.WEBP'), 'bbbb.webp');
      // 折叠形撞了：取原名序第一条（`_Mascot.webp` < `_mascot.WEBP`）。
      expect(a.storedNameOf('_MASCOT.webp'), 'aaaa.webp');
      expect(a.storedNameOf('_BG.PNG'), 'cccc.png');
      // 非 ASCII 不折叠。
      expect(a.storedNameOf('_é.png'), isNull);
      expect(a.storedNameOf('_É.png'), 'dddd.png');
      expect(a.storedNameOf('_missing.png'), isNull);
      expect(SrsMediaAliases.empty.storedNameOf('_bg.png'), isNull);
    });

    test('storedNames 按原名序，asMap 不可改', () {
      expect(a.storedNames.toList(), <String>[
        'aaaa.webp',
        'cccc.png',
        'bbbb.webp',
        'dddd.png',
      ]);
      expect(a.asMap, hasLength(4));
      expect(() => a.asMap.clear(), throwsUnsupportedError);
    });

    test('fromMap(first:)：超上限时 first 里的原名先占位，其余按原名序填剩下的；不超上限时与不给 first 相同', () {
      // 对数上限：first 里排在最后的几个也留住，挤掉的是其余里排在后面的。
      final Map<String, String> many = <String, String>{
        for (int i = 0; i < kSrsMediaAliasesMaxPairs + 2; i++)
          '_m${i.toString().padLeft(5, '0')}.png': '$i.png',
      };
      final String last =
          '_m${(kSrsMediaAliasesMaxPairs + 1).toString().padLeft(5, '0')}.png';
      final SrsMediaAliases kept = SrsMediaAliases.fromMap(
        many,
        first: <String>{last},
      );
      expect(kept.length, kSrsMediaAliasesMaxPairs);
      expect(kept.asMap[last], '${kSrsMediaAliasesMaxPairs + 1}.png');
      expect(
        kept.asMap.containsKey(
          '_m${(kSrsMediaAliasesMaxPairs - 1).toString().padLeft(5, '0')}.png',
        ),
        isFalse,
      );
      // 仍按原名序存放，线格式往返不变（内核按同一套校验读回来一对不少）。
      expect(kept.asMap.keys.last, last);
      expect(SrsMediaAliases.fromWire(kept.toWire()), kept);
      // 不超上限：first 不影响结果。
      final Map<String, String> few = <String, String>{
        '_a.png': '1.png',
        '_b.png': '2.png',
      };
      expect(
        SrsMediaAliases.fromMap(few, first: <String>{'_b.png'}),
        SrsMediaAliases.fromMap(few),
      );
    });

    test('值相等（与插入顺序无关），线格式往返不变', () {
      final SrsMediaAliases x = SrsMediaAliases.fromMap(<String, String>{
        '_a.png': '1.png',
        '_b.png': '2.png',
      });
      final SrsMediaAliases y = SrsMediaAliases.fromMap(<String, String>{
        '_b.png': '2.png',
        '_a.png': '1.png',
      });
      expect(x, y);
      expect(x.hashCode, y.hashCode);
      expect(SrsMediaAliases.fromWire(x.toWire()), x);
      expect(
        x,
        isNot(SrsMediaAliases.fromMap(<String, String>{'_a.png': '1.png'})),
      );
      expect(
        x,
        isNot(
          SrsMediaAliases.fromMap(<String, String>{
            '_a.png': '1.png',
            '_b.png': '3.png',
          }),
        ),
      );
    });
  });

  test('字段键按设置类处理：改别名表推进内容指纹（界面状态只推 view 计数，视图缓存会看不到新别名）', () {
    expect(SrsFieldKeys.mediaAliases, 'mediaAliases');
    expect(
      srsFieldClassOf(SrsEntityKind.noteType, SrsFieldKeys.mediaAliases),
      SrsFieldClass.setting,
    );
  });

  test('克隆带上别名表', () {
    final SrsMediaAliases aliases = SrsMediaAliases.fromMap(<String, String>{
      '_mascot.webp': 'aaaa.webp',
    });
    final SrsNoteTypeView src = SrsNoteTypeView(
      id: 'nt-src',
      ankiNum: 1,
      kind: SrsNoteTypeKind.standard,
      name: 'Src',
      fields: const <SrsFieldDef>[SrsFieldDef(id: 'f1', name: 'Front', ord: 0)],
      templates: const <SrsTemplateDef>[],
      css: '',
      termFieldId: null,
      deletedAt: null,
      builtinKey: null,
      edits: SrsEntityEdits(const <String, SrsRegister>{}),
      mediaAliases: aliases,
    );
    int n = 7000;
    final SrsNewNoteType copy = srsCloneNoteType(
      profileUid: kP,
      source: src,
      name: 'Copy',
      createdAt: 2,
      nextAnkiNum: () => n++,
    );
    expect(copy.mediaAliases, aliases);
  });

  test('内核物化视图 `ma` → SrsNoteTypeView.mediaAliases（同一套校验；没有 = 空表）', () {
    const String nt = 'nt-media-aliases';
    const SrsEntityRecord record = SrsEntityRecord(
      id: nt,
      profileUid: kP,
      kind: SrsEntityKind.noteType,
      payload: <String, Object?>{'ankiNum': 1, 'ntKind': 'standard'},
    );
    SrsNoteTypeView view(Object? value) {
      final List<SrsEditItem> edits = <SrsEditItem>[
        if (value != null)
          SrsEditItem.of(
            SrsFieldEdit(
              profileUid: kP,
              entityKind: SrsEntityKind.noteType,
              entityId: nt,
              fieldKey: SrsFieldKeys.mediaAliases,
              dot: const SrsDot('w', 1),
              ctx: SrsCausalContext.empty(),
              value: value,
              hlc: const Hlc(1, 0, 'w'),
              timeSource: SrsTimeSource.wall,
              machine: true,
            ),
            null,
          ),
      ];
      return srsMaterializeNoteTypes(<(SrsEntitySource, SrsBuiltinNoteType?)>[
        (SrsEntitySource.record(record, edits), null),
      ]).single;
    }

    expect(view(null).mediaAliases, SrsMediaAliases.empty);
    expect(view('not a list').mediaAliases, SrsMediaAliases.empty);
    final SrsNoteTypeView v = view(<Object?>[
      <Object?>['_z.webp', 'zzzz.webp'],
      <Object?>['_a.webp', 'aaaa.webp'],
      <Object?>['_bad.png', 'sub/x.png'],
    ]);
    expect(v.mediaAliases.toWire(), <List<String>>[
      <String>['_a.webp', 'aaaa.webp'],
      <String>['_z.webp', 'zzzz.webp'],
    ]);
    expect(v.mediaAliases.storedNameOf('_A.WEBP'), 'aaaa.webp');
    expect(v.edits[SrsFieldKeys.mediaAliases]?.value, isA<List<Object?>>());
  });
}
