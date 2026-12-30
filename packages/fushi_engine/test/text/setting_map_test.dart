import 'dart:io';

import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';
import 'package:test/test.dart';

void main() {
  const String header = 'id\tsource\treplacement\n';
  const String rows = 'A\t海\t川\nAA\t海辺\t海\nB\t[a]\t山\nC\t未定\t\n';
  const String a = '[[SETTING_A]]';
  const String aa = '[[SETTING_AA]]';
  final SettingMap settings = SettingMap.parse(header + rows);
  test(
    'longest literal matches, idempotent masking and single-pass restoration',
    () {
      const String source = '海辺、海、[a]';
      final String masked = settings.mask(source);
      expect(masked, '$aa、$a、[[SETTING_B]]');
      expect(settings.mask(masked), masked);
      expect(settings.restore(masked, original: true), source);
      expect(settings.restoreChecked(masked, masked), '海、川、山');
      expect(settings.restoreChecked(masked, '$a、$aa、[[SETTING_B]]'), '川、海、山');
    },
  );
  test('截断不切开受保护的词；词条首尾空白不算；遮不回去的还原认得出', () {
    expect(settings.clip('あ海辺い', 2), 'あ');
    expect(settings.clip('あ海辺い', 3), 'あ海辺');
    expect(settings.clip('海辺', 1), '');
    expect(settings.clip('あいう', 2), 'あい');
    expect(SettingMap.empty.clip('あいう', 2), 'あい');
    expect(
      settings.restoreJson(
        {'tone': 'あい$aa', 'other': 'あい$aa'},
        maskedSource: aa,
        original: true,
        maxChars: const <String, int>{'tone': 3},
      ),
      {'tone': 'あい', 'other': 'あい海辺'},
    );
    final SettingMap spaced = SettingMap.parse('${header}S\t 海 \t川');
    expect(
      spaced.mask(spaced.restore(' [[SETTING_S]] ', original: true).trim()),
      '[[SETTING_S]]',
    );
    expect(
      settings.restoresCleanly({
        'a': [aa, '浜$a'],
      }),
      isTrue,
    );
    // 「海」+「辺」会先命中更长的「海辺」。
    expect(settings.restoresCleanly('${a}辺'), isFalse);
    expect(
      settings.maskJson({
        'a': ['海辺', 1],
      }),
      {
        'a': [aa, 1],
      },
    );
  });
  test('reject missing, duplicated, foreign, broken or unfilled markers', () {
    for (final String out in [
      '',
      '$a$a',
      aa,
      '[[SETTING_BAD]]',
      '[[SETTING_A]',
      '[[setting_A]]',
    ]) {
      expect(() => settings.restoreChecked(a, out), throwsFormatException);
    }
    expect(() => settings.restore(settings.mask('未定')), throwsFormatException);
    expect(settings.restore(settings.mask('未定'), original: true), '未定');
    expect(() => settings.mask('[[SETTING_UNKNOWN]]'), throwsFormatException);
  });
  test(
    'structured replies only use supplied markers and cannot overwrite keys',
    () {
      expect(
        settings.restoreJson({
          a: [aa, 1, true],
        }, maskedSource: a + aa),
        {
          '川': ['海', 1, true],
        },
      );
      expect(
        () => settings.restoreJson([aa], maskedSource: a),
        throwsFormatException,
      );
      expect(
        () => settings.restoreJson({a: 1, '川': 2}, maskedSource: a),
        throwsFormatException,
      );
    },
  );
  test('TSV validates schema and rejects collisions and reserved syntax', () {
    for (final String bad in [
      '',
      'id\tsource\n',
      for (final String row in [
        'A\tx\ty',
        'D\t海\ty',
        'a\tx\ty',
        'D\t \ty',
        'D\tz',
        '$a\tz\tz',
        'D\tz\t$a',
        'D\t$a\tz',
        'D\tz\ty\tx',
      ])
        header + rows + row,
    ]) {
      expect(() => SettingMap.parse(bad), throwsFormatException);
    }
    expect(
      SettingMap.parse('\ufeff${header}D\t"a""b"\tfoo\r\n').mask('a"b'),
      '[[SETTING_D]]',
    );
    expect(SettingMap.parse(header).isEmpty, isTrue);
    expect(
      SettingMap.parse(header + rows.replaceFirst('川', '空')).fingerprint,
      isNot(settings.fingerprint),
    );
  });
  test('missing file disables protection, invalid file fails closed', () async {
    final Directory dir = await Directory.systemTemp.createTemp(
      'setting-map-test',
    );
    addTearDown(() => dir.delete(recursive: true));
    final File file = File('${dir.path}/setting-map.tsv');
    expect((await SettingMap.load(file: file)).isEmpty, isTrue);
    await file.writeAsString('bad');
    await expectLater(SettingMap.load(file: file), throwsFormatException);
    await file.writeAsString(header + rows);
    expect(
      (await SettingMap.load(file: file)).fingerprint,
      settings.fingerprint,
    );
  });
  test(
    'series rules stay local, with speech-only readings and pending rows',
    () {
      const List<CastTextSubstitution> table = [
        CastTextSubstitution(source: '海', replacement: '旧'),
        CastTextSubstitution(source: '空', replacement: '海'),
        CastTextSubstitution.name(written: '風音', reading: 'かざね'),
        CastTextSubstitution(source: '雪', replacement: '', enabled: false),
      ];
      final List<CastTextSubstitution> render = settings.renderingTable(table);
      expect(
        applyCastSubstitutions('海辺空風音雪', settings.maskingTable(table)),
        '$aa$a風音雪',
      );
      expect(applyCastSubstitutions('海辺空風音雪', render), '海海風音雪');
      expect(applyCastSpokenSubstitutions('海辺空風音雪', render), '海海かざね雪');
      expect(() => applyCastSubstitutions('未定', render), throwsFormatException);
      expect(applyCastSubstitutions('海', table), '旧');
      expect(SettingMap.empty.renderingTable(table), same(table));
    },
  );
}
