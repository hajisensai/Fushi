import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_remote_api_handlers.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:test/test.dart';

/// 远程查词请求的可选维度（语言 / 简繁开关 / 振假名 / 请求方词典选择 `dictionaries` /
/// popup 窄结果 / 阶段计时）都经 [LookupQuery] 原样交给 service 的唯一入口
/// [FushiRemoteLookupService.lookup]；回执 `dictionaryConfigApplied` 由 service 在
/// [LookupOutcome] 里报告，handler 不按类型猜。另含 `/api/library/dictionaries` 清单条目
/// 的目录字段。

/// 记下收到的每一份查询；[appliesConfig] 模拟「认识请求方词典选择」的 host。
class _RecordingLookup implements FushiRemoteLookupService {
  _RecordingLookup({this.appliesConfig = true, this.popupCapable = true});

  final bool appliesConfig;

  /// false = 模拟不做窄结果的 service：popupOnly 请求也回完整结果。
  final bool popupCapable;
  final List<LookupQuery> queries = <LookupQuery>[];

  @override
  Future<LookupOutcome> lookup(LookupQuery query) async {
    queries.add(query);
    final bool applied = appliesConfig && query.dictionaryConfig != null;
    if (query.popupOnly && popupCapable) {
      return LookupOutcome(
        popup: const RemoteDictionaryPopupLookup(
          popupJson: '[]',
          bestLength: 1,
        ),
        dictionaryConfigApplied: applied,
      );
    }
    return LookupOutcome(
      result: DictionarySearchResult(searchTerm: query.rawTerm, bestLength: 1),
      dictionaryConfigApplied: applied,
    );
  }

  @override
  Future<RemoteAudioLookup?> lookupAudio({
    required String expression,
    required String reading,
  }) async => null;
}

const Map<String, Object?> _selection = <String, Object?>{
  'excluded': <String>['Hidden'],
  'order': <String>['B', 'A'],
};

void main() {
  group('handler：请求体 → LookupQuery → 响应', () {
    test('词典选择、语言、简繁开关、振假名一并进同一份查询；回执 true', () async {
      final _RecordingLookup lookup = _RecordingLookup();
      final Map<String, dynamic> resp =
          await buildRemoteDictionaryLookupResponse(<String, dynamic>{
            'term': '忙しい',
            'maximumTerms': 7,
            kRemoteLookupDictionariesField: _selection,
            kRemoteLookupLanguageField: 'ja',
            kRemoteLookupChineseScriptVariantsField: true,
            kRemoteLookupRubyField: <Object>[
              <String, Object>{'s': 0, 'e': 1, 'r': 'せわ'},
            ],
          }, lookup: lookup);
      final LookupQuery q = lookup.queries.single;
      expect(q.rawTerm, '忙しい');
      expect(q.maxTerms, 7);
      expect(q.popupOnly, isFalse);
      expect(q.dictionaryConfig?.excluded, <String>{'Hidden'});
      expect(q.dictionaryConfig?.order, <String>['B', 'A']);
      expect(q.language, 'ja');
      expect(q.chineseScriptVariants, isTrue);
      expect(q.rubySpans, <FushiRubySpan>[
        const FushiRubySpan(start: 0, end: 1, reading: 'せわ'),
      ]);
      expect(resp[kRemoteLookupDictionaryConfigAppliedField], isTrue);
      expect(resp['result'], isNotNull);
    });

    test('popupOnly ⇒ 查询声明 popupOnly，timing 透传，响应只带 bestLength', () async {
      final _RecordingLookup lookup = _RecordingLookup();
      final RemoteDictionaryPopupTiming timing = RemoteDictionaryPopupTiming();
      final Map<String, dynamic> resp =
          await buildRemoteDictionaryLookupResponse(
            <String, dynamic>{
              'term': '忙しい',
              'popupOnly': true,
              kRemoteLookupDictionariesField: _selection,
            },
            lookup: lookup,
            popupTiming: timing,
          );
      expect(lookup.queries.single.popupOnly, isTrue);
      expect(identical(lookup.queries.single.timing, timing), isTrue);
      expect(resp[kRemoteLookupDictionaryConfigAppliedField], isTrue);
      expect(resp['popupJson'], '[]');
      expect(resp['result'], <String, dynamic>{'bestLength': 1});
    });

    test('popupOnly + record ⇒ 必须是完整结果（要写历史），响应仍收窄成 bestLength', () async {
      final _RecordingLookup lookup = _RecordingLookup();
      final Map<String, dynamic> resp =
          await buildRemoteDictionaryLookupResponse(<String, dynamic>{
            'term': '忙しい',
            'popupOnly': true,
            'record': true,
          }, lookup: lookup);
      expect(lookup.queries.single.popupOnly, isFalse);
      expect(resp['result'], <String, dynamic>{'bestLength': 1});
    });

    test('service 对 popupOnly 回完整结果也合法：响应同形', () async {
      final _RecordingLookup lookup = _RecordingLookup(popupCapable: false);
      final Map<String, dynamic> resp =
          await buildRemoteDictionaryLookupResponse(<String, dynamic>{
            'term': '忙しい',
            'popupOnly': true,
          }, lookup: lookup);
      expect(resp['result'], <String, dynamic>{'bestLength': 1});
      expect(resp['popupJson'], isNotNull);
    });

    test('不带选择 ⇒ 查询里没有选择，不带回执', () async {
      final _RecordingLookup lookup = _RecordingLookup();
      final Map<String, dynamic> resp =
          await buildRemoteDictionaryLookupResponse(<String, dynamic>{
            'term': '忙しい',
            kRemoteLookupLanguageField: 'ja',
          }, lookup: lookup);
      expect(lookup.queries.single.dictionaryConfig, isNull);
      expect(lookup.queries.single.language, 'ja');
      expect(
        resp.containsKey(kRemoteLookupDictionaryConfigAppliedField),
        isFalse,
      );
    });

    test('畸形选择（非对象 / 两个名单都不是数组）当没给：不带回执', () async {
      for (final Object? malformed in <Object?>[
        'A,B',
        <String>['A'],
        <String, Object?>{'excluded': 'A', 'order': 3},
        <String, Object?>{},
      ]) {
        final _RecordingLookup lookup = _RecordingLookup();
        final Map<String, dynamic> resp =
            await buildRemoteDictionaryLookupResponse(<String, dynamic>{
              'term': '忙しい',
              kRemoteLookupDictionariesField: malformed,
            }, lookup: lookup);
        expect(
          lookup.queries.single.dictionaryConfig,
          isNull,
          reason: '$malformed',
        );
        expect(
          resp.containsKey(kRemoteLookupDictionaryConfigAppliedField),
          isFalse,
          reason: '$malformed',
        );
      }
    });

    test('名单里的非字符串 / 空串项丢弃，其余照用', () async {
      final _RecordingLookup lookup = _RecordingLookup();
      await buildRemoteDictionaryLookupResponse(<String, dynamic>{
        'term': '忙しい',
        kRemoteLookupDictionariesField: <String, Object?>{
          'excluded': <Object?>['X', 3, '', null],
        },
      }, lookup: lookup);
      expect(lookup.queries.single.dictionaryConfig?.excluded, <String>{'X'});
      expect(lookup.queries.single.dictionaryConfig?.order, isEmpty);
    });

    test('空名单也是一份权威选择', () async {
      final _RecordingLookup lookup = _RecordingLookup();
      final Map<String, dynamic> resp =
          await buildRemoteDictionaryLookupResponse(<String, dynamic>{
            'term': 't',
            kRemoteLookupDictionariesField: <String, Object?>{
              'excluded': <String>[],
              'order': <String>[],
            },
          }, lookup: lookup);
      expect(lookup.queries.single.dictionaryConfig?.isEmpty, isTrue);
      expect(resp[kRemoteLookupDictionaryConfigAppliedField], isTrue);
    });

    test('service 没按选择查（不认识它的 host）⇒ 不带回执', () async {
      final _RecordingLookup lookup = _RecordingLookup(appliesConfig: false);
      final Map<String, dynamic> full =
          await buildRemoteDictionaryLookupResponse(<String, dynamic>{
            'term': '忙しい',
            kRemoteLookupDictionariesField: _selection,
          }, lookup: lookup);
      final Map<String, dynamic> popup =
          await buildRemoteDictionaryLookupResponse(<String, dynamic>{
            'term': '忙しい',
            'popupOnly': true,
            kRemoteLookupDictionariesField: _selection,
          }, lookup: lookup);
      expect(
        full.containsKey(kRemoteLookupDictionaryConfigAppliedField),
        isFalse,
      );
      expect(
        popup.containsKey(kRemoteLookupDictionaryConfigAppliedField),
        isFalse,
      );
    });

    test('空 term 不查词、不带回执', () async {
      final _RecordingLookup lookup = _RecordingLookup();
      final Map<String, dynamic> resp =
          await buildRemoteDictionaryLookupResponse(<String, dynamic>{
            'term': ' ',
            kRemoteLookupDictionariesField: _selection,
          }, lookup: lookup);
      expect(lookup.queries, isEmpty);
      expect(
        resp.containsKey(kRemoteLookupDictionaryConfigAppliedField),
        isFalse,
      );
    });

    test('RemoteLookupDictionaryConfig.toJson 经 wire 往返不变', () {
      const RemoteLookupDictionaryConfig config = RemoteLookupDictionaryConfig(
        excluded: <String>{'Hidden'},
        order: <String>['A'],
      );
      final RemoteLookupDictionaryConfig? back = remoteLookupDictionaryConfigOf(
        <String, dynamic>{kRemoteLookupDictionariesField: config.toJson()},
      );
      expect(back?.excluded, config.excluded);
      expect(back?.order, config.order);
    });
  });

  group('RemoteDictionaryInfo', () {
    test('全字段往返；null 字段不写进 JSON', () {
      const RemoteDictionaryInfo full = RemoteDictionaryInfo(
        name: 'JMdict',
        type: 'term',
        formatKey: 'yomichan',
        revision: 'jmdict4',
        displayName: '辞書',
        sourceLanguage: 'ja',
        defaultEnabled: false,
      );
      final RemoteDictionaryInfo back = RemoteDictionaryInfo.fromJson(
        full.toJson(),
      );
      expect(back.defaultEnabled, isFalse);
      expect(back.name, 'JMdict');
      expect(back.type, 'term');
      expect(back.formatKey, 'yomichan');
      expect(back.revision, 'jmdict4');
      expect(back.displayName, '辞書');
      expect(back.sourceLanguage, 'ja');

      const RemoteDictionaryInfo bare = RemoteDictionaryInfo(
        name: 'Old',
        type: 'term',
      );
      expect(bare.toJson(), <String, Object?>{'name': 'Old', 'type': 'term'});
    });

    test('fromJson 宽容：老 host 缺键、非字符串、空白串一律 null', () {
      final RemoteDictionaryInfo old = RemoteDictionaryInfo.fromJson(
        const <String, Object?>{'name': 'Old', 'type': 'term'},
      );
      expect(old.formatKey, isNull);
      expect(old.revision, isNull);
      expect(old.displayName, isNull);
      expect(old.sourceLanguage, isNull);
      expect(old.defaultEnabled, isNull);
      final RemoteDictionaryInfo weird = RemoteDictionaryInfo.fromJson(
        const <String, Object?>{
          'name': 'W',
          'type': 'term',
          'formatKey': 3,
          'revision': '  ',
          'displayName': null,
          'sourceLanguage': <String>['ja'],
          'defaultEnabled': 'false',
        },
      );
      expect(weird.defaultEnabled, isNull);
      expect(weird.formatKey, isNull);
      expect(weird.revision, isNull);
      expect(weird.displayName, isNull);
      expect(weird.sourceLanguage, isNull);
    });

    DictionaryMetaRow row({
      String metadataJson = '{}',
      String? languageOverride,
      String? displayName,
      String hiddenLanguagesJson = '[]',
    }) => DictionaryMetaRow(
      name: 'JMdict',
      formatKey: 'yomichan',
      order: 0,
      type: 'term',
      metadataJson: metadataJson,
      hiddenLanguagesJson: hiddenLanguagesJson,
      collapsedLanguagesJson: '[]',
      expandedLanguagesJson: '[]',
      languageOverride: languageOverride,
      displayName: displayName,
    );

    test('fromMetadataRow：revision / sourceLanguage 取 metadataJson，显示名取列', () {
      final RemoteDictionaryInfo info = RemoteDictionaryInfo.fromMetadataRow(
        row(
          metadataJson: '{"revision":"jmdict4","sourceLanguage":"ja"}',
          displayName: '辞書',
        ),
      );
      expect(info.name, 'JMdict');
      expect(info.type, 'term');
      expect(info.formatKey, 'yomichan');
      expect(info.revision, 'jmdict4');
      expect(info.sourceLanguage, 'ja');
      expect(info.displayName, '辞書');
    });

    test(
      'fromMetadataRow：languageOverride 优先于 index.json 的 sourceLanguage',
      () {
        expect(
          RemoteDictionaryInfo.fromMetadataRow(
            row(
              metadataJson: '{"sourceLanguage":"ja"}',
              languageOverride: 'zh-Hant',
            ),
          ).sourceLanguage,
          'zh-Hant',
        );
        // 空白 override 当没指定（与 Dictionary.effectiveSourceLanguage 同判据）。
        expect(
          RemoteDictionaryInfo.fromMetadataRow(
            row(metadataJson: '{"sourceLanguage":"ja"}', languageOverride: ' '),
          ).sourceLanguage,
          'ja',
        );
      },
    );

    test('fromMetadataRow：metadataJson 畸形 / 缺键 ⇒ 目录字段 null，name / type 照发', () {
      final RemoteDictionaryInfo info = RemoteDictionaryInfo.fromMetadataRow(
        row(metadataJson: '{not json', displayName: ''),
      );
      expect(info.name, 'JMdict');
      expect(info.revision, isNull);
      expect(info.sourceLanguage, isNull);
      expect(info.displayName, isNull);
      expect(info.toJson().containsKey('revision'), isFalse);
    });

    test('fromMetadataRow：defaultEnabled = hiddenLanguagesJson 不含 ja', () {
      bool? enabledOf(String hidden) => RemoteDictionaryInfo.fromMetadataRow(
        row(hiddenLanguagesJson: hidden),
      ).defaultEnabled;
      expect(enabledOf('[]'), isTrue);
      expect(enabledOf('["ja"]'), isFalse);
      expect(enabledOf('["en","ja"]'), isFalse);
      expect(enabledOf('["en"]'), isTrue);
      // 畸形 / 非数组当没关（与服务端装载时的默认过滤同一判据）。
      expect(enabledOf('{oops'), isTrue);
      expect(enabledOf('"ja"'), isTrue);
      expect(
        RemoteDictionaryInfo.isDictionaryHiddenByDefault(
          row(hiddenLanguagesJson: '["ja"]'),
        ),
        isTrue,
      );
    });
  });
}
