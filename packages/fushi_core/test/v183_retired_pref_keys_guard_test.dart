import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// 族里一个必然命中的键（前缀 + 片段 + 后缀之间各插一段运行时值）。
String _probeKey(PrefKeyFamily<Object?> family) =>
    '${family.prefix}probe${family.marker}probe${family.suffix}';

/// 退役键族（`kV183RetiredPrefKeyFamilies`）的拦截守卫。
///
/// 族由各项 PR 追加：追加后，下面按族遍历的用例自动覆盖它——库的每个偏好写入口写它都抛
/// [StateError]、删除照常放行。判定只认这份列表，不经开库上下文的登记表（测试库用的是
/// 空登记表，照样拦）。
void main() {
  group('v183RetiredPrefFamilyOf', () {
    final PrefKeyFamily<Object?> prefixed = PrefKeyFamily.retired(
      prefix: 'zz_old_',
      movedTo: 'zz_table',
    );
    final PrefKeyFamily<Object?> marked = PrefKeyFamily.retired(
      marker: '::zz_marker::',
      movedTo: 'zz_other',
    );
    final List<PrefKeyFamily<Object?>> families = <PrefKeyFamily<Object?>>[
      prefixed,
      marked,
    ];

    test('按族匹配，返回命中的那一族', () {
      expect(
        v183RetiredPrefFamilyOf('zz_old_book-1', families: families),
        same(prefixed),
      );
      expect(
        v183RetiredPrefFamilyOf('src:a::zz_marker::b', families: families),
        same(marked),
      );
      expect(v183RetiredPrefFamilyOf('zz_new_x', families: families), isNull);
      expect(isV183RetiredPrefKey('zz_old_x', families: families), isTrue);
      expect(isV183RetiredPrefKey('other', families: families), isFalse);
    });

    test('写错误说明值搬去了哪', () {
      expect(
        retiredPrefWriteError('zz_old_x', prefixed).message,
        allOf(contains('zz_old_x'), contains('zz_table')),
      );
    });

    test('默认取唯一来源，族全是 retired 形态', () {
      for (final PrefKeyFamily<Object?> family in kV183RetiredPrefKeyFamilies) {
        expect(family.isRetired, isTrue, reason: family.staticName);
        expect(
          v183RetiredPrefFamilyOf(_probeKey(family)),
          same(family),
          reason: family.staticName,
        );
      }
    });
  });

  group('库的偏好写入口拒写退役键', () {
    late FushiDatabase db;
    setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
    tearDown(() => db.close());

    for (final PrefKeyFamily<Object?> family in kV183RetiredPrefKeyFamilies) {
      final String key = _probeKey(family);
      test('${family.staticName} → ${family.retiredMovedTo}', () async {
        final Matcher refused = throwsA(isA<StateError>());
        await expectLater(db.setPref(key, 's:x'), refused);
        await expectLater(db.setPrefs(<String, String>{key: 's:x'}), refused);
        await expectLater(db.insertPrefIfAbsent(key, 's:x'), refused);
        await expectLater(db.putPrefRowUnstamped(key, 's:x'), refused);
        await expectLater(db.setPrefIfNewer(key, 's:x', updatedAt: 1), refused);
        await expectLater(
          db.writePrefRowsDirect(<String, String?>{key: 's:x'}, () async {
            await db.customStatement(
              'INSERT INTO preferences (key, value) VALUES (?, ?)',
              <Object>[key, 's:x'],
            );
          }),
          refused,
        );
        expect(
          await db.getPref(key),
          isNull,
          reason: 'refused writes roll back',
        );

        // 旧行（迁移前遗留）可以删，也只能删：改写同样拒。
        await db.customStatement(
          'INSERT INTO preferences (key, value) VALUES (?, ?)',
          <Object>[key, 's:old'],
        );
        await expectLater(
          db.compareAndSetPref(key, expectedValue: 's:old', newValue: 's:x'),
          refused,
        );
        expect(await db.getPref(key), 's:old');
        await db.deletePref(key);
        expect(await db.getPref(key), isNull);
      });

      test('${family.staticName}：族内改名放行、跨族改名拒绝', () async {
        final String other =
            '${family.prefix}other${family.marker}'
            'other${family.suffix}';
        await db.customStatement(
          'INSERT INTO preferences (key, value, updated_at) VALUES (?, ?, ?)',
          <Object>[key, 's:old', 7],
        );
        await db.customStatement(
          'INSERT INTO preferences (key, value, updated_at) VALUES (?, ?, ?)',
          <Object>[other, 's:overwritten', 9],
        );
        // 跨族（退役 → 非退役、非退役 → 退役）不能借改名搬值。
        await expectLater(
          db.renamePrefRows(<String, String>{key: 'zz_not_retired'}),
          throwsArgumentError,
        );
        await expectLater(
          db.renamePrefRows(<String, String>{'zz_not_retired': key}),
          throwsArgumentError,
        );
        expect(
          await db.renamePrefRows(<String, String>{
            key: other,
            '${family.prefix}absent': '${family.prefix}absent2',
          }),
          1,
        );
        expect(await db.getPref(key), isNull);
        expect(await db.getPref(other), 's:old');
        expect(await db.getPrefUpdatedAt(other), 7, reason: 'LWW 戳随行带走');
      });
    }
  });

  test('退役键片：整族 / 一个键 / 一片按键名精确切，LIKE 通配符按字面', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final RetiredPrefFamily family = kRetiredSourceScanIndex;
    final String prefix = family.prefix;
    // 退役键写入口拒写，按 v182 的存量直接落行（迁移段面对的就是这样的库）。
    for (final String key in <String>[
      '${prefix}1',
      '${prefix}1~a/b.epub',
      '${prefix}1~c',
      '${prefix}12',
      '${prefix}12~x',
      // `_` 在 LIKE 里是单字符通配：按字面转义，不把 `mediaXsource…` 算进族。
      'mediaXsource_scan_index_1',
      'MEDIA_SOURCE_SCAN_INDEX_1',
    ]) {
      await db.customStatement(
        'INSERT INTO preferences (key, value) VALUES (?, ?)',
        <Object>[key, 's:$key'],
      );
    }
    Future<List<String>> keys(RetiredPrefSlice slice) async => <String>[
      for (final PreferenceRow row in await db.getRetiredPrefRows(slice))
        row.key,
    ]..sort();

    expect(await keys(family.key('1')), <String>['${prefix}1']);
    expect(await keys(family.under('1~')), <String>[
      '${prefix}1~a/b.epub',
      '${prefix}1~c',
    ]);
    expect(family.under('1~').restOf('${prefix}1~a/b.epub'), 'a/b.epub');
    expect(await keys(family.all), hasLength(5));

    expect(await db.deleteRetiredPrefRows(family.under('1~')), 2);
    expect(await keys(family.all), <String>[
      '${prefix}1',
      '${prefix}12',
      '${prefix}12~x',
    ]);
    expect(await db.deleteRetiredPrefRows(family.all), 3);
    expect(await db.getPref('mediaXsource_scan_index_1'), isNotNull);
    expect(await db.getPref('MEDIA_SOURCE_SCAN_INDEX_1'), isNotNull);
  });

  test('退役键片只能从登记的退役族上切：每条 RetiredPrefFamily 都在唯一来源里', () {
    expect(kV183RetiredPrefKeyFamilies, <PrefKeyFamily<Object?>>[
      for (final RetiredPrefFamily f in kV183RetiredPrefFamilies) f.declaration,
    ]);
    for (final RetiredPrefFamily f in kV183RetiredPrefFamilies) {
      expect(
        v183RetiredPrefFamilyOf(f.key('x').keyOrPrefix),
        same(f.declaration),
        reason: '$f',
      );
    }
    expect(
      kRetiredF5bStateFamilies.values,
      everyElement(isIn(kV183RetiredPrefFamilies)),
    );
  });

  test('非退役键照常写', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    const String key = 'zz_not_retired_probe';
    expect(isV183RetiredPrefKey(key), isFalse);
    await db.setPref(key, 's:x');
    expect(await db.getPref(key), 's:x');
  });
}
