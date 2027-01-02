import 'package:fushi_cli/fushi_cli.dart';
import 'package:test/test.dart';

void main() {
  group('normalizeSrsMinedImportLanguageTag', () {
    test('归一主语言与文字子标签，地区推出中文简繁', () {
      expect(normalizeSrsMinedImportLanguageTag('ja'), 'ja');
      expect(normalizeSrsMinedImportLanguageTag(' JA_jp '), 'ja');
      expect(normalizeSrsMinedImportLanguageTag('en-US'), 'en');
      expect(normalizeSrsMinedImportLanguageTag('zh'), 'zh');
      expect(normalizeSrsMinedImportLanguageTag('zh-Hans-CN'), 'zh-Hans');
      expect(normalizeSrsMinedImportLanguageTag('zh_CN'), 'zh-Hans');
      expect(normalizeSrsMinedImportLanguageTag('zh-TW'), 'zh-Hant');
      expect(normalizeSrsMinedImportLanguageTag('zh-Hant-HK'), 'zh-Hant');
    });

    test('拒绝空串、und、非 BCP-47 形态', () {
      for (final String? bad in <String?>[
        null,
        '',
        '   ',
        'und',
        'UND-JP',
        'a',
        '123',
        'ja-',
        '-ja',
        'ja--JP',
        '日本語',
        'abcdefghi',
        'ja-!',
      ]) {
        expect(
          normalizeSrsMinedImportLanguageTag(bad),
          isNull,
          reason: 'bad=$bad',
        );
      }
    });

    test('列表校验去重保序并拦截任意非法项', () {
      expect(
        normalizeSrsMinedImportLanguages(const <String>[
          'ja-JP',
          'en',
          'ja',
          'zh-TW',
        ], name: 'language'),
        <String>['ja', 'en', 'zh-Hant'],
      );
      expect(
        () => normalizeSrsMinedImportLanguages(const <String>[
          'ja',
          'und',
        ], name: 'language'),
        throwsFormatException,
      );
    });
  });

  group('parseSrsMinedImportTimeBound / parseSrsMinedImportTimeRange', () {
    test('纯日期 YYYY-MM-DD：起点 00:00:00.000，终点含当日 23:59:59.999', () {
      final ({int? sinceMs, int? untilMs}) range = parseSrsMinedImportTimeRange(
        since: '2026-09-01',
        until: '2026-09-01',
      );
      expect(range.sinceMs, DateTime(2026, 9, 1).millisecondsSinceEpoch);
      expect(range.untilMs, DateTime(2026, 9, 2).millisecondsSinceEpoch - 1);
      expect(range.sinceMs!, lessThan(range.untilMs!));
    });

    test('支持带 Z、时区偏移与本地 ISO-8601 以及非负毫秒时间戳', () {
      expect(
        parseSrsMinedImportTimeBound(
          '2026-09-01T12:30:45.12Z',
          isEnd: false,
          name: 'since',
        ),
        DateTime.utc(2026, 9, 1, 12, 30, 45, 120).millisecondsSinceEpoch,
      );
      expect(
        parseSrsMinedImportTimeBound(
          '2026-09-01T20:30:00+08:00',
          isEnd: true,
          name: 'until',
        ),
        DateTime.utc(2026, 9, 1, 12, 30, 0).millisecondsSinceEpoch,
      );
      expect(
        parseSrsMinedImportTimeBound(
          '2026-09-01 08:15:00',
          isEnd: false,
          name: 'since',
        ),
        DateTime(2026, 9, 1, 8, 15, 0).millisecondsSinceEpoch,
      );
      expect(
        parseSrsMinedImportTimeBound(1000, isEnd: false, name: 'since'),
        1000,
      );
      expect(
        parseSrsMinedImportTimeBound('2024-02-29', isEnd: false, name: 'since'),
        DateTime(2024, 2, 29).millisecondsSinceEpoch,
      );
    });

    test('拒绝不存在日期、非法格式、负时间戳、非字符串非整数、起止倒置', () {
      for (final Object? bad in <Object?>[
        '',
        '   ',
        'not-a-date',
        '2026/09/01',
        '2026-09',
        '20260901',
        '2026-02-29',
        '2026-02-30',
        '2026-13-01',
        '2026-09-01T25:00:00Z',
        '2026-09-01T12:60:00Z',
        '2026-09-01T12:00:00+25:00',
        -1,
        true,
        12.34,
      ]) {
        expect(
          () => parseSrsMinedImportTimeBound(bad, isEnd: false, name: 'since'),
          throwsFormatException,
          reason: 'bad=$bad',
        );
      }

      expect(
        () => parseSrsMinedImportTimeRange(
          since: '2026-09-10',
          until: '2026-09-01',
        ),
        throwsFormatException,
      );
      expect(
        () => parseSrsMinedImportTimeRange(
          since: '2026-09-01T12:00:01Z',
          until: '2026-09-01T12:00:00Z',
        ),
        throwsFormatException,
      );
    });
  });

  group('normalizeSrsMinedImportSources', () {
    test('去重保序并拒绝未知来源', () {
      expect(
        normalizeSrsMinedImportSources(const <String>[
          'book',
          'video',
          'book',
        ], name: 'source'),
        <String>['book', 'video'],
      );
      expect(
        () => normalizeSrsMinedImportSources(const <String>[
          'podcast',
        ], name: 'source'),
        throwsFormatException,
      );
    });
  });
}
