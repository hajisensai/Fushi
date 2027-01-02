/// 用户对配字幕的两个固定选择，以及「先找现成的，找不到再识别」的判据。
///
/// - [SubtitleFormatChoice]：几条都合适时先要哪种格式。下载前的排序都读它。
/// - [SubtitleMissingChoice]：网上找不到时怎么办。
///
/// 两项都可以不定（null = 每次问）。长期保留的存在偏好里；只管这一次的记在
/// [SubtitleSearchLedger]，进程结束就没了。
library;

import 'package:fushi_core/fushi_core.dart' show PrefKey, PrefKind, PrefPolicy;
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_language_preference.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';

/// 下载字幕先要哪种格式（[SubtitleFormatChoice] 的名字；空串 = 每次问）。
const PrefKey<String> kSubtitleFormatChoicePref = PrefKey<String>(
  'video_subtitle_preferred_format',
  defaultValue: '',
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 网上找不到字幕时怎么办（[SubtitleMissingChoice] 的名字；空串 = 每次问）。
const PrefKey<String> kSubtitleMissingChoicePref = PrefKey<String>(
  'video_subtitle_missing_action',
  defaultValue: '',
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

enum SubtitleFormatChoice {
  any,
  ass,
  srt;

  static SubtitleFormatChoice? fromWire(String? raw) {
    for (final SubtitleFormatChoice v in values) {
      if (v.name == raw) return v;
    }
    return null;
  }
}

enum SubtitleMissingChoice {
  /// 识别：有图形字幕就识别图形字幕，没有就语音识别。
  recognize,

  /// 先空着。
  leave;

  static SubtitleMissingChoice? fromWire(String? raw) {
    for (final SubtitleMissingChoice v in values) {
      if (v.name == raw) return v;
    }
    return null;
  }
}

class SubtitleUserChoices {
  const SubtitleUserChoices({this.format, this.missing});

  factory SubtitleUserChoices.read(PrefStore prefs) => SubtitleUserChoices(
    format: SubtitleFormatChoice.fromWire(
      prefs.prefOf<String>(
        kSubtitleFormatChoicePref.name,
        kSubtitleFormatChoicePref.defaultValue,
      ),
    ),
    missing: SubtitleMissingChoice.fromWire(
      prefs.prefOf<String>(
        kSubtitleMissingChoicePref.name,
        kSubtitleMissingChoicePref.defaultValue,
      ),
    ),
  );

  factory SubtitleUserChoices.fromJson(Map<String, Object?> json) =>
      SubtitleUserChoices(
        format: SubtitleFormatChoice.fromWire(json['format'] as String?),
        missing: SubtitleMissingChoice.fromWire(json['missing'] as String?),
      );

  final SubtitleFormatChoice? format;
  final SubtitleMissingChoice? missing;

  bool get isComplete => format != null && missing != null;

  Map<String, Object?> toJson() => <String, Object?>{
    'format': format?.name,
    'missing': missing?.name,
  };

  @override
  bool operator ==(Object other) =>
      other is SubtitleUserChoices &&
      other.format == format &&
      other.missing == missing;

  @override
  int get hashCode => Object.hash(format, missing);
}

/// 下载前的排序：语言优先，同语言里偏好格式在前、看不出格式的（压缩包）居中。
/// 只排序、不丢弃，同一档内保持原来的先后。
List<VideoSubtitleCandidate> rankSubtitleCandidates(
  List<VideoSubtitleCandidate> items, {
  required String? language,
  required SubtitleFormatChoice? format,
}) => rankByPreferredLanguage(
  rankBySubtitleFormat(
    items,
    format,
    (VideoSubtitleCandidate c) => subtitleCandidateFormat(c),
  ),
  language,
  (VideoSubtitleCandidate c) => c.language,
);

List<T> rankBySubtitleFormat<T>(
  List<T> items,
  SubtitleFormatChoice? format,
  SubtitleFormatChoice? Function(T item) formatOf,
) {
  if (format == null || format == SubtitleFormatChoice.any) return items;
  final List<T> matching = <T>[], unknown = <T>[], others = <T>[];
  for (final T item in items) {
    final SubtitleFormatChoice? f = formatOf(item);
    (f == format
            ? matching
            : f == null
            ? unknown
            : others)
        .add(item);
  }
  return <T>[...matching, ...unknown, ...others];
}

/// 候选是哪种格式；压缩包、没写扩展名的看不出来 = null，别的格式 = any。
SubtitleFormatChoice? subtitleCandidateFormat(VideoSubtitleCandidate c) {
  if (c.isArchivePack) return null;
  final RegExpMatch? m = RegExp(
    r'\.(ass|ssa|srt|vtt|sub|smi)$',
    caseSensitive: false,
  ).firstMatch(c.fileName.trim());
  return switch (m?.group(1)?.toLowerCase()) {
    null => null,
    'ass' || 'ssa' => SubtitleFormatChoice.ass,
    'srt' => SubtitleFormatChoice.srt,
    _ => SubtitleFormatChoice.any,
  };
}

/// 一集搜过在线字幕之后的结论。
enum SubtitleSearchFinding {
  /// 来源都正常应答，没有能用的。
  none,

  /// 有能用的候选。
  found,

  /// 没搜成：没配来源、认不出作品、来源报错。不等于没有。
  failed,
}

/// 为什么现在还不能识别。
enum SubtitleRecognizeBlock {
  /// 这一集还没搜过在线字幕。
  notSearched,

  /// 搜过了，要用户在 app 里回答怎么办。
  needsAnswer,
}

/// 「先找现成的，再识别」的凭据：谁搜过、结果如何、用户怎么答的。
///
/// 都由 Fushi 自己记：搜索由字幕服务写，回答由 app 弹窗写。外部 AI 没有参数能代答，
/// 所以它说「搜过了」「用户同意了」都不算数。唯一的例外是 [skipSearch]：单独一条命令，
/// 点名了哪几集才生效。
class SubtitleSearchLedger {
  final Map<String, ({SubtitleSearchFinding finding, int order})> _searched =
      <String, ({SubtitleSearchFinding finding, int order})>{};
  final Map<String, ({SubtitleMissingChoice choice, int order})> _answers =
      <String, ({SubtitleMissingChoice choice, int order})>{};
  final Set<String> _unrestricted = <String>{};
  int _order = 0;

  static String _key(String bookUid, String? language) =>
      '${normalizeSubtitleLanguageCode(language) ?? ''}\n$bookUid';

  /// [language] 为 null = 没限定语言，对哪种语言都算搜过。
  void recordSearch(
    String bookUid,
    String? language,
    SubtitleSearchFinding finding,
  ) {
    final String key = _key(bookUid, language);
    // 结论没变，用户先前的回答就还算数：不算一次新的搜索。
    if (_searched[key]?.finding == finding) return;
    _searched[key] = (finding: finding, order: ++_order);
  }

  /// 这一集限定过哪几种语言搜索。
  Set<String> searchedLanguages(String bookUid) => <String>{
    for (final String key in _searched.keys)
      if (key.split('\n') case [
        final String language,
        ...final List<String> rest,
      ] when language.isNotEmpty && rest.join('\n') == bookUid)
        language,
  };

  SubtitleSearchFinding? finding(String bookUid, String? language) =>
      _search(bookUid, language)?.finding;

  ({SubtitleSearchFinding finding, int order})? _search(
    String bookUid,
    String? language,
  ) {
    // 没说哪种语言：这一集最近一次搜索就是。
    if (normalizeSubtitleLanguageCode(language) == null) {
      ({SubtitleSearchFinding finding, int order})? latest;
      for (final MapEntry<String, ({SubtitleSearchFinding finding, int order})>
          e
          in _searched.entries) {
        if (e.key.substring(e.key.indexOf('\n') + 1) == bookUid &&
            (latest == null || e.value.order > latest.order)) {
          latest = e.value;
        }
      }
      return latest;
    }
    final ({SubtitleSearchFinding finding, int order})? own =
        _searched[_key(bookUid, language)];
    final ({SubtitleSearchFinding finding, int order})? any =
        _searched[_key(bookUid, null)];
    if (own == null || any == null) return own ?? any;
    return own.order > any.order ? own : any;
  }

  /// 用户在弹窗里的回答，只对这几集有效。
  void recordAnswer(Iterable<String> bookUids, SubtitleMissingChoice choice) {
    for (final String uid in bookUids) {
      _answers[uid] = (choice: choice, order: ++_order);
    }
  }

  SubtitleMissingChoice? answer(String bookUid) => _answers[bookUid]?.choice;

  /// 用户明确说不用先找、直接识别（`video sub-skip-search`）；只到 Fushi 关闭为止。
  void skipSearch(Iterable<String> bookUids) => _unrestricted.addAll(bookUids);

  /// 收回 [skipSearch]；返回确实收回了的（已经不在的不算）。
  List<String> undoSkipSearch(Iterable<String> bookUids) =>
      bookUids.where(_unrestricted.remove).toList();

  bool skipsSearch(String bookUid) => _unrestricted.contains(bookUid);

  /// 能不能识别这一集；null = 可以。
  ///
  /// 长期选了「识别」时，只有确实搜过、确实没有才自动放行；有候选或没搜成都要当面再答一次，
  /// 而且得是搜完之后答的。
  SubtitleRecognizeBlock? recognizeBlock(
    String bookUid,
    String? language, {
    required SubtitleMissingChoice? remembered,
  }) {
    if (_unrestricted.contains(bookUid)) return null;
    final ({SubtitleSearchFinding finding, int order})? search = _search(
      bookUid,
      language,
    );
    final ({SubtitleMissingChoice choice, int order})? answered =
        _answers[bookUid];
    if (search == null) {
      // 识别只出得来音频本身的语言，和搜的那种可以不同（想要中文、听的是日语）。用户看过
      // 那次搜索的结果还选了识别，就是答应了这一集。
      final ({SubtitleSearchFinding finding, int order})? other = _search(
        bookUid,
        null,
      );
      return other != null &&
              answered != null &&
              answered.order > other.order &&
              answered.choice == SubtitleMissingChoice.recognize
          ? null
          : SubtitleRecognizeBlock.notSearched;
    }
    if (answered != null && answered.order > search.order) {
      return answered.choice == SubtitleMissingChoice.recognize
          ? null
          : SubtitleRecognizeBlock.needsAnswer;
    }
    return search.finding == SubtitleSearchFinding.none &&
            remembered == SubtitleMissingChoice.recognize
        ? null
        : SubtitleRecognizeBlock.needsAnswer;
  }
}

/// 进程里唯一的一份。
final SubtitleSearchLedger subtitleSearchLedger = SubtitleSearchLedger();
