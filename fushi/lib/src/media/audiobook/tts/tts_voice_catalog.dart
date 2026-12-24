/// 语音服务返回的声音清单整理成「语言 → 人 → 模型版本」。纯逻辑，不渲染。
///
/// 微软的清单有上千条，同一个人的每个模型版本（`en-US-AvaNeural`、
/// `en-US-Ava:DragonHDLatestNeural`…）各占一条；用户要挑的是「哪个人的声音」，
/// 版本是选中之后的事，所以按人合并。别家的 id 没有这种结构，一条就是一个人。
library;

import 'package:flutter/foundation.dart' show immutable;
import 'package:fushi/src/utils/misc/language_names.dart';
import 'package:fushi_core/fushi_core.dart' show foldMediaTitle;
import 'package:fushi_engine/tts/tts_types.dart';

enum TtsVoiceGender { female, male, other }

/// 一个人的一个模型版本。[model] 空串 = 标准版。
typedef TtsVoiceVariant = ({TtsVoice voice, String model});

/// 清单里的一个人。
@immutable
class TtsVoicePerson {
  const TtsVoicePerson({
    required this.name,
    required this.alias,
    required this.gender,
    required this.language,
    required this.region,
    required this.locale,
    required this.variants,
    required this.haystack,
  });

  final String name;

  /// 另一种写法（`七海` 的 `Nanami`）；没有时为空。
  final String alias;
  final TtsVoiceGender gender;

  /// 主语言子标签（`en`）；空串 = 服务没报语言，自成一组。
  final String language;

  /// 地区子标签（`US`）；没有时为空。
  final String region;
  final String locale;

  /// 第一个是默认版本。
  final List<TtsVoiceVariant> variants;

  /// 归一后的可搜文字。
  final String haystack;

  /// 稳定标识：默认版本的声音 id。
  String get key => variants.first.voice.id;

  bool hasVoice(String id) =>
      variants.any((TtsVoiceVariant v) => v.voice.id == id);

  bool get highDefinition =>
      variants.any((TtsVoiceVariant v) => v.model.startsWith('Dragon HD'));
}

final RegExp _localePrefix = RegExp(r'^[a-z]{2,3}(-[A-Za-z]+)*?-(?=[A-Z])');
final RegExp _namedModel = RegExp(
  r'^(.+?)((?:Turbo)?Multilingual|Dialects|Indic)$',
);
final RegExp _modelWords = RegExp('(?<=[a-z])(?=[A-Z])|(?<=HD)(?=[A-Z])');
final RegExp _whitespace = RegExp(r'\s+');

/// 微软声音 id 拆成人名与模型；不是这种 id 返回 null。微软的 id 以自己的语言开头
/// （`en-US-Ava:…`、多人对话的 `en-Multitalker:…`）；别家也有带冒号的 id
/// （`model:alex`），那不是「人:模型」，拆了会把不同的人并成一个。
({String person, String model})? parseMicrosoftVoiceId(
  String id,
  String locale,
) {
  final String language = locale.split('-').first;
  if (language.isEmpty || !id.startsWith('$language-')) return null;
  if (!id.contains(':') && !id.endsWith('Neural')) return null;
  final String rest = id.startsWith('$locale-')
      ? id.substring(locale.length + 1)
      : id.replaceFirst(_localePrefix, '');
  final String stem = rest.endsWith('Neural')
      ? rest.substring(0, rest.length - 'Neural'.length)
      : rest;
  final int colon = stem.indexOf(':');
  String person = stem;
  String model = '';
  if (colon > 0) {
    person = stem.substring(0, colon);
    model = stem.substring(colon + 1);
  } else if (_namedModel.firstMatch(stem) case final RegExpMatch m) {
    person = m.group(1)!;
    model = m.group(2)!;
  }
  if (person.isEmpty) return null;
  if (model.endsWith('Latest')) {
    model = model.substring(0, model.length - 'Latest'.length);
  }
  return (person: person, model: model.split(_modelWords).join(' '));
}

TtsVoiceGender _genderOf(String? raw) => switch (raw?.toLowerCase()) {
  'female' => TtsVoiceGender.female,
  'male' => TtsVoiceGender.male,
  _ => TtsVoiceGender.other,
};

/// `Antonín` / `Antonin`：id 里的名字只是去掉了重音，不值得再写一遍。
bool _differsOnlyByAccents(String name, String ascii) {
  if (name.length != ascii.length) return false;
  for (int i = 0; i < name.length; i++) {
    final int c = name.codeUnitAt(i);
    final bool accentedLatin = c >= 0xC0 && c < 0x250;
    if (c != ascii.codeUnitAt(i) && !accentedLatin) return false;
  }
  return true;
}

/// 整理好的清单。
class TtsVoiceCatalog {
  TtsVoiceCatalog._(this.people, this.uiTag);

  /// [preferHighDefinition]：同一个人有高清（Dragon HD）版本时默认用它；按字符计费、
  /// 高清更贵的服务传 false，默认仍是标准版。
  factory TtsVoiceCatalog(
    List<TtsVoice> voices, {
    required String uiTag,
    bool preferHighDefinition = true,
  }) {
    final Map<String, List<({TtsVoice voice, String person, String model})>>
    byPerson =
        <String, List<({TtsVoice voice, String person, String model})>>{};
    for (final TtsVoice v in voices) {
      final ({String person, String model})? parsed = parseMicrosoftVoiceId(
        v.id,
        v.locale,
      );
      byPerson
          .putIfAbsent(
            parsed == null
                ? v.id
                : '${v.locale}\n${parsed.person.toLowerCase()}\n${v.gender}',
            () => <({TtsVoice voice, String person, String model})>[],
          )
          .add((
            voice: v,
            person: parsed?.person ?? '',
            model: parsed?.model ?? '',
          ));
    }
    int rank(TtsVoiceVariant v) {
      if (v.model.isEmpty) return preferHighDefinition ? 1 : 0;
      return v.model == 'Dragon HD' ? (preferHighDefinition ? 0 : 1) : 2;
    }

    return TtsVoiceCatalog._(<TtsVoicePerson>[
      for (final List<({TtsVoice voice, String person, String model})> group
          in byPerson.values)
        _person(group, rank, uiTag),
    ], uiTag);
  }

  static TtsVoicePerson _person(
    List<({TtsVoice voice, String person, String model})> group,
    int Function(TtsVoiceVariant v) rank,
    String uiTag,
  ) {
    final TtsVoice first = group.first.voice;
    final String person = group.first.person;
    // 当地写法的名字（`七海`）只有标准版 / 多语言版带；多语言版后面还跟着模型名。
    String local = '';
    for (final ({TtsVoice voice, String person, String model}) v in group) {
      if (v.voice.displayName.contains(person)) continue;
      local = v.model.isEmpty
          ? v.voice.displayName
          : v.voice.displayName.split(' ').first;
      if (v.model.isEmpty) break;
    }
    final String name = person.isEmpty
        ? first.displayName
        : (local.isEmpty ? person : local);
    final List<String> parts = first.locale.split(RegExp('[-_]'));
    final String language = parts.first.toLowerCase();
    final String region = parts
        .skip(1)
        .firstWhere((String p) => p.length == 2, orElse: () => '')
        .toUpperCase();
    final List<TtsVoiceVariant> unordered = <TtsVoiceVariant>[
      for (final ({TtsVoice voice, String person, String model}) v in group)
        (voice: v.voice, model: v.model),
    ];
    return TtsVoicePerson(
      name: name,
      alias: _differsOnlyByAccents(name, person) ? '' : person,
      gender: _genderOf(first.gender),
      language: language,
      region: region,
      locale: first.locale,
      // 稳定分档：同档保持服务给的顺序。
      variants: <TtsVoiceVariant>[
        for (int r = 0; r <= 2; r++)
          for (final TtsVoiceVariant v in unordered)
            if (rank(v) == r) v,
      ],
      haystack: <String>[
        name,
        person,
        first.locale,
        if (language.isNotEmpty) ...<String>[
          languageDisplayName(language, uiTag: uiTag),
          languageDisplayName(language, uiTag: 'en'),
          languageAutonym(language) ?? '',
        ],
        if (region.isNotEmpty) ...<String>[
          regionDisplayName(region, uiTag: uiTag),
          regionDisplayName(region, uiTag: 'en'),
        ],
        for (final TtsVoiceVariant v in unordered) ...<String>[
          v.voice.id,
          v.voice.displayName,
          v.model,
        ],
      ].map(foldMediaTitle).toSet().join('\n'),
    );
  }

  final List<TtsVoicePerson> people;
  final String uiTag;

  /// 全部语言（按界面语言的名字排序）。没报语言的声音也算一门（空串），排在最后：
  /// 漏掉它，按语言浏览时那些声音就谁也看不到。
  late final List<String> languages = () {
    final Set<String> codes = <String>{
      for (final TtsVoicePerson p in people) p.language,
    };
    final bool unlabelled = codes.remove('');
    return <String>[
      ...sortLanguageCodes(codes, uiTag: uiTag),
      if (unlabelled) '',
    ];
  }();

  TtsVoicePerson? personOf(String voiceId) =>
      people.where((TtsVoicePerson p) => p.hasVoice(voiceId)).firstOrNull;

  /// 每个词都要命中（人名、语言名、地区名、模型、id）；空查询 = 全部。
  List<TtsVoicePerson> search(String query) {
    final List<String> needles = <String>[
      for (final String word in query.split(_whitespace))
        if (foldMediaTitle(word) case final String folded
            when folded.isNotEmpty)
          folded,
    ];
    if (needles.isEmpty) return people;
    return <TtsVoicePerson>[
      for (final TtsVoicePerson p in people)
        if (needles.every(p.haystack.contains)) p,
    ];
  }
}

/// [people]（同一门语言）里先试哪几个：[defaultVoiceId]（该语言的开箱声音）打头，再从
/// 有高清版本的人里男女交替取，主地区（开箱声音所在地区）优先。人不多时返回空——
/// 一眼看得完，不需要推荐。
List<TtsVoicePerson> recommendedTtsVoices(
  List<TtsVoicePerson> people, {
  required String? defaultVoiceId,
  int limit = 6,
}) {
  if (people.length <= limit * 2) return const <TtsVoicePerson>[];
  final TtsVoicePerson? standard = defaultVoiceId == null
      ? null
      : people
            .where((TtsVoicePerson p) => p.hasVoice(defaultVoiceId))
            .firstOrNull;
  final List<TtsVoicePerson> hd = <TtsVoicePerson>[
    for (final TtsVoicePerson p in people)
      if (p.highDefinition && !identical(p, standard)) p,
  ];
  List<TtsVoicePerson> pool(TtsVoiceGender gender) => <TtsVoicePerson>[
    for (final bool home in <bool>[true, false])
      for (final TtsVoicePerson p in hd)
        if (p.gender == gender &&
            (standard == null || p.locale == standard.locale) == home)
          p,
  ];
  final List<TtsVoicePerson> female = pool(TtsVoiceGender.female);
  final List<TtsVoicePerson> male = pool(TtsVoiceGender.male);
  final List<TtsVoicePerson> result = <TtsVoicePerson>[?standard];
  for (int i = 0; i < female.length || i < male.length; i++) {
    if (i < female.length) result.add(female[i]);
    if (i < male.length) result.add(male[i]);
  }
  return result.take(limit).toList();
}
