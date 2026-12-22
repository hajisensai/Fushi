/// 「这个合集 / 这一集用哪份专名表」的显式选择（反馈 6nGZMKyxke）。
///
/// 没选过时专名表跟作品走（[SubtitleWorkContext.workKey]），行为与引入本文件之前一致。
/// 选了之后按「单集自己的选择 → 所在合集的选择 → 作品键」取第一个，由
/// `SubtitleWorkContextLoader` 解析进 [SubtitleWorkContext.glossaryKey] /
/// [SubtitleWorkContext.episodeGlossaryKeys]；app、互联 host 任务与 `subgen` 都经它，
/// 不各写一套继承规则。
///
/// 存在设备本地偏好 [kSubtitleGlossaryBindingsPref]：键里有本库自增的合集 id，换台设备
/// 指向别的合集。
library;

import 'dart:convert';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';

/// 偏好键：JSON 对象 `{"collection:<id>" | "book:<bookUid>": "<专名表键>"}`。
const String kSubtitleGlossaryBindingsPref = 'video_subtitle_glossary_bindings';

/// 合集自己那份专名表的键（与合集的作品键同一个，见 `SubtitleWorkContextLoader`）。
String subtitleCollectionGlossaryKey(int collectionId) =>
    'collection:$collectionId';

/// 单集单独一份专名表的键。
String subtitleBookGlossaryKey(String bookUid) =>
    '$kSubtitleBookGlossaryPrefix$bookUid';

/// 全部显式选择的快照。选择的主体与专名表键同形：合集 `collection:<id>`、单集
/// `book:<bookUid>`。
class SubtitleGlossaryBindings {
  const SubtitleGlossaryBindings._(this._keys);

  /// 值缺失 / 损坏当作什么都没选（专名表照旧跟作品走）。
  factory SubtitleGlossaryBindings.decode(String? raw) {
    if (raw == null || raw.trim().isEmpty) return empty;
    try {
      final Object? decoded = jsonDecode(raw);
      return SubtitleGlossaryBindings._(<String, String>{
        if (decoded is Map<String, Object?>)
          for (final MapEntry<String, Object?> e in decoded.entries)
            if (e.value case final String key when key.isNotEmpty) e.key: key,
      });
    } on FormatException {
      return empty;
    }
  }

  static const SubtitleGlossaryBindings empty = SubtitleGlossaryBindings._(
    <String, String>{},
  );

  final Map<String, String> _keys;

  bool get isEmpty => _keys.isEmpty;

  String? forCollection(int collectionId) =>
      _keys[subtitleCollectionGlossaryKey(collectionId)];

  String? forBook(String bookUid) => _keys[subtitleBookGlossaryKey(bookUid)];
}

Future<SubtitleGlossaryBindings> loadSubtitleGlossaryBindings(
  FushiDatabase database,
) async => SubtitleGlossaryBindings.decode(
  await database.getPref(kSubtitleGlossaryBindingsPref),
);

/// 记下合集的选择；[glossaryKey] null = 清掉（跟作品走）。
Future<void> setSubtitleCollectionGlossary(
  FushiDatabase database,
  int collectionId,
  String? glossaryKey,
) => _setBinding(
  database,
  subtitleCollectionGlossaryKey(collectionId),
  glossaryKey,
);

/// 记下单集的选择；[glossaryKey] null = 清掉（继承合集）。
Future<void> setSubtitleBookGlossary(
  FushiDatabase database,
  String bookUid,
  String? glossaryKey,
) => _setBinding(database, subtitleBookGlossaryKey(bookUid), glossaryKey);

/// 读改写在一个事务里：并发改两个合集不会互相覆盖。空了就删键。
Future<void> _setBinding(
  FushiDatabase database,
  String subject,
  String? glossaryKey,
) => database.transaction(() async {
  final Map<String, String> next = <String, String>{
    ...(await loadSubtitleGlossaryBindings(database))._keys,
  };
  if (glossaryKey == null) {
    next.remove(subject);
  } else {
    next[subject] = glossaryKey;
  }
  if (next.isEmpty) {
    await database.deletePref(kSubtitleGlossaryBindingsPref);
  } else {
    await database.setPref(kSubtitleGlossaryBindingsPref, jsonEncode(next));
  }
});

/// 库里一份可选的专名表。
class SubtitleGlossaryOption {
  const SubtitleGlossaryOption({
    required this.glossaryKey,
    required this.entryCount,
    this.title,
    this.sample = const <String>[],
  });

  /// 不带语言后缀的键（日语与普通话各一张，选一次两种语言都跟着走）。
  final String glossaryKey;

  /// 各语言合计条数。
  final int entryCount;

  /// 所属合集 / 作品 / 视频的名字；认不出（目录 / 标题散列、合集已删）为 null。
  final String? title;

  /// 前几个条目的写法：没有名字时靠它认出是哪份表。
  final List<String> sample;
}

/// 库里已有的全部非空专名表，有名字的在前、按名字排。
Future<List<SubtitleGlossaryOption>> loadSubtitleGlossaryOptions(
  FushiDatabase database,
) async {
  final Map<String, List<SubtitleGlossaryEntry>> byKey =
      <String, List<SubtitleGlossaryEntry>>{};
  for (final VideoSubtitleGlossaryRow row
      in await database.getAllVideoSubtitleGlossaries()) {
    byKey
        .putIfAbsent(
          subtitleGlossaryBaseKey(row.workKey),
          () => <SubtitleGlossaryEntry>[],
        )
        .addAll(SubtitleGlossary.decode(row.glossaryJson).entries);
  }
  final List<SubtitleGlossaryOption> out = <SubtitleGlossaryOption>[
    for (final MapEntry<String, List<SubtitleGlossaryEntry>> e in byKey.entries)
      if (e.value.isNotEmpty)
        SubtitleGlossaryOption(
          glossaryKey: e.key,
          entryCount: e.value.length,
          title: await _titleOf(database, e.key),
          sample: <String>[
            for (final SubtitleGlossaryEntry entry in e.value.take(3)) entry.ja,
          ],
        ),
  ];
  out.sort((SubtitleGlossaryOption a, SubtitleGlossaryOption b) {
    final String? ta = a.title;
    final String? tb = b.title;
    if ((ta == null) != (tb == null)) return ta == null ? 1 : -1;
    final int byTitle = (ta ?? '').compareTo(tb ?? '');
    return byTitle != 0 ? byTitle : a.glossaryKey.compareTo(b.glossaryKey);
  });
  return out;
}

/// 存储键去掉语言后缀（[VideoSubtitleLanguage.glossaryKey] 的逆）。
String subtitleGlossaryBaseKey(String storedKey) {
  for (final VideoSubtitleLanguage language in VideoSubtitleLanguage.values) {
    final String suffix = language.glossaryKey('');
    if (suffix.isNotEmpty && storedKey.endsWith(suffix)) {
      return storedKey.substring(0, storedKey.length - suffix.length);
    }
  }
  return storedKey;
}

Future<String?> _titleOf(FushiDatabase database, String glossaryKey) async {
  final int separator = glossaryKey.indexOf(':');
  if (separator < 0) return null;
  final String kind = glossaryKey.substring(0, separator);
  final String id = glossaryKey.substring(separator + 1);
  final String? title = switch (kind) {
    'collection' => switch (int.tryParse(id)) {
      final int collectionId => (await database.getMediaCollectionById(
        collectionId,
      ))?.name,
      null => null,
    },
    'work' => switch (int.tryParse(id)) {
      final int workId => (await database.getVideoMetadataWorkById(
        workId,
      ))?.title,
      null => null,
    },
    'book' => (await database.getVideoBookByBookUid(id))?.title,
    _ => null,
  };
  return title == null || title.trim().isEmpty ? null : title;
}
