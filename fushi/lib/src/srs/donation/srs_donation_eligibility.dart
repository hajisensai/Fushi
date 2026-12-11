/// 复习历史捐赠的资格判据与偏好（设计 `docs/specs/2026-11-26-srs-review-donation.md`「客户端」）。
///
/// - 首次提示：当前 profile 评分复习 ≥ [kSrsDonationMinReviews] 次，且最早一次复习距今
///   ≥ [kSrsDonationMinDays] 天；
/// - 「以后再说」：[kSrsDonationSnooze]（30 天）内不再出现；「不再提示」：横幅永不出现
///   （复习页「⋯」里的捐赠入口照常可用）；
/// - 已捐过：复习数比上次捐赠多 ≥ max(1000, 上次的 50%) 且距上次 ≥ 30 天时，横幅改为「更新捐赠」；
/// - 服务端记着的是旧格式（2026-12 前的 .apkg，带词头 / 读音）：提示一次「已改成不含内容的新格式」
///   （[SrsDonationPromptKind.reformat]），不受「以后再说」/「不再提示」与复习量门槛影响。
/// - 词与查词数据（docs/specs/2026-12-11-srs-rwkv-content-lookup.md「C」）：新捐赠者默认包含（捐赠页一行开关，
///   按下「捐赠」即按页上的同意文案同意）；按旧文案捐过的人没有同意过，升级后提示一次
///   （[SrsDonationPromptKind.content]），选定之前不上传内容文件（[srsDonationIncludesContent]）。
///
/// 判据是纯函数 [srsDonationPromptOf]，偏好读写收在 [SrsDonationPrefs]；两者都不碰平台
/// （平台门是 `store_compliance.dart` 的 `srsDonationAvailable`，由调用方传进 `available`）。
///
/// 「捐没捐过、捐了多少、什么时候」只认服务端（[SrsDonationRecord]，来自 GET / PUT 的同一形状响应），
/// 本机偏好不存镜像：捐赠身份按 profile 算、跨设备共享，镜像在别的设备上必然缺失（电脑上捐了、
/// 手机上照样弹「了解并捐赠」）。偏好只留本机的横幅选择。
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:fushi_engine/foundation/pref_store.dart';

/// 首次提示的最少评分复习次数（上游作者认可 1000 / 14 天，2026-11-26）。
const int kSrsDonationMinReviews = 1000;

/// 首次提示要求最早一次复习距今的最少天数。
const int kSrsDonationMinDays = 14;

/// 「以后再说」之后多久再出现。
const Duration kSrsDonationSnooze = Duration(days: 30);

/// 已捐过的用户再次提示「更新捐赠」的最短间隔。
const Duration kSrsDonationUpdateInterval = Duration(days: 30);

/// 已捐过的用户再次提示所需的最少新增复习数（与「上次的 50%」取大）。
const int kSrsDonationUpdateMinNewReviews = 1000;

/// 偏好键（登记在 `preference_keys.dart`；跟随 Profile，与捐赠身份同一粒度）。
///
/// bool：「不再提示」。
const String kSrsDonationNeverPrefKey = 'srs_donation_never';

/// int（毫秒时间戳，0 = 没有）：「以后再说」到期时刻。
const String kSrsDonationSnoozeUntilPrefKey = 'srs_donation_snooze_until';

/// bool：旧格式捐赠的「已改成新格式」提示已处理过（提示过一次，或已确认服务端上不是旧格式）。
const String kSrsDonationReformatPromptedPrefKey =
    'srs_donation_reformat_prompted';

/// int：词与查词数据的选择（[SrsDonationContentChoice] 的下标；0 = 还没选过）。
const String kSrsDonationContentChoicePrefKey = 'srs_donation_content_choice';

/// bool：已捐赠者的「新增词与查词数据」提示已处理过（横幅上点过按钮，或已在捐赠页做了选择）。
const String kSrsDonationContentPromptedPrefKey =
    'srs_donation_content_prompted';

/// String（JSON 字符串数组，牌组 ID）：捐赠页排除的牌组——这些牌组（含子牌组）里的卡在内容文件里只留 id。
const String kSrsDonationContentExcludedDecksPrefKey =
    'srs_donation_content_excluded_decks';

/// 词与查词数据（内容文件）的选择。
enum SrsDonationContentChoice {
  /// 还没选过：新捐赠者按页上的默认（开）走，按下「捐赠」即记成 [include]；已捐赠者等提示里选定。
  undecided,

  /// 包含（同意了内容文件的文案）。
  include,

  /// 不包含。
  exclude,
}

/// 这次捐赠带不带内容文件 / 捐赠页的开关显示开还是关：[available]（有收件人公钥）且用户选了包含，或还没选过的
/// 新捐赠者（默认开，按下「捐赠」即同意）。[donatedBefore] 不知道（服务端状态没取到）时调用方传 true：
/// 已捐赠者没有明确同意前一律不带（spec「已有捐赠者……确认前不传新对象」）。
bool srsDonationIncludesContent({
  required bool available,
  required SrsDonationContentChoice choice,
  required bool donatedBefore,
}) =>
    available &&
    (choice == SrsDonationContentChoice.include ||
        (choice == SrsDonationContentChoice.undecided && !donatedBefore));

/// 捐赠页要不要显示「新增词与查词数据」的选择卡：可用、服务端确认捐过、还没选过。
bool srsDonationNeedsContentDecision({
  required bool available,
  required SrsDonationContentChoice choice,
  required bool donated,
}) => available && donated && choice == SrsDonationContentChoice.undecided;

/// 服务端记着的一份捐赠（GET / PUT 成功响应）：文件里的复习条数、卡片数、上传时刻，以及它是不是
/// 旧格式（[legacyFormat]：2026-12 前上传的 .apkg，带词头 / 读音；新格式 .revlog 只有复习记录）。
typedef SrsDonationRecord = ({
  int reviews,
  int cards,
  DateTime updatedAt,
  bool legacyFormat,
});

/// 横幅形态。
enum SrsDonationPromptKind {
  /// 还没捐过：「了解并捐赠」。
  donate,

  /// 捐过、又攒了足够多的新复习：「更新捐赠」。
  update,

  /// 服务端上是旧格式（带单词）的捐赠：「已改成不含内容的新格式，更新捐赠」，只提示一次。
  reformat,

  /// 按旧文案捐过、还没对「词与查词数据」做选择：提示一次，进捐赠页选。
  content,
}

/// 捐赠相关偏好的快照。
class SrsDonationPrefsState {
  const SrsDonationPrefsState({
    this.never = false,
    this.snoozeUntil,
    this.reformatPrompted = false,
    this.contentChoice = SrsDonationContentChoice.undecided,
    this.contentPrompted = false,
    this.contentExcludedDecks = const <String>[],
  });

  final bool never;
  final DateTime? snoozeUntil;

  /// 见 [kSrsDonationReformatPromptedPrefKey]。
  final bool reformatPrompted;

  /// 见 [kSrsDonationContentChoicePrefKey]。
  final SrsDonationContentChoice contentChoice;

  /// 见 [kSrsDonationContentPromptedPrefKey]。
  final bool contentPrompted;

  /// 见 [kSrsDonationContentExcludedDecksPrefKey]。
  final List<String> contentExcludedDecks;
}

/// 已捐过时再次提示所需的新增复习数：max(1000, 上次的 50%)。
int srsDonationUpdateThreshold(int lastReviews) =>
    math.max(kSrsDonationUpdateMinNewReviews, (lastReviews / 2).ceil());

/// 横幅的本机前置门：平台可用、没选「不再提示」、不在「以后再说」期内，且复习量过了首次门槛
/// （1000 次 / 14 天；捐过的人当时必然过过，所以两种横幅共用）。门不开就不必去问服务端。
bool srsDonationPromptGateOpen({
  required bool available,
  required int totalReviews,
  required int? daysSinceFirstReview,
  required SrsDonationPrefsState prefs,
  required DateTime now,
}) {
  if (!available || prefs.never) return false;
  final DateTime? snooze = prefs.snoozeUntil;
  if (snooze != null && now.isBefore(snooze)) return false;
  return totalReviews >= kSrsDonationMinReviews &&
      daysSinceFirstReview != null &&
      daysSinceFirstReview >= kSrsDonationMinDays;
}

/// 要不要为「旧格式提示」去问服务端：平台可用、这条提示还没处理过，且复习量过了首次门槛（捐过的人当时
/// 必然过过）。与 [srsDonationPromptGateOpen] 取或：「不再提示」/「以后再说」挡不住它。
bool srsDonationReformatGateOpen({
  required bool available,
  required int totalReviews,
  required int? daysSinceFirstReview,
  required SrsDonationPrefsState prefs,
}) =>
    available &&
    !prefs.reformatPrompted &&
    totalReviews >= kSrsDonationMinReviews &&
    daysSinceFirstReview != null &&
    daysSinceFirstReview >= kSrsDonationMinDays;

/// 要不要为「新增词与查词数据」提示去问服务端（提示只对已捐赠者）：平台可用、内容上传可用（有收件人公钥）、
/// 还没选过也没处理过这条提示，且复习量过了首次门槛。与 [srsDonationReformatGateOpen] 一样不受「以后再说」/
/// 「不再提示」影响：这是对已捐出数据的范围变更，不是再次劝捐。
bool srsDonationContentGateOpen({
  required bool available,
  required bool contentAvailable,
  required int totalReviews,
  required int? daysSinceFirstReview,
  required SrsDonationPrefsState prefs,
}) =>
    available &&
    contentAvailable &&
    prefs.contentChoice == SrsDonationContentChoice.undecided &&
    !prefs.contentPrompted &&
    totalReviews >= kSrsDonationMinReviews &&
    daysSinceFirstReview != null &&
    daysSinceFirstReview >= kSrsDonationMinDays;

/// 首页该不该出捐赠横幅、出哪一种；null = 不出。
///
/// [totalReviews] 是当前 profile 全部历史的评分复习次数，[daysSinceFirstReview] 是最早一次
/// 复习距今的天数（没有复习时为 null）。[donation] 是服务端记着的捐赠（null = 没捐过 / 已撤回）；
/// 服务端状态还不知道（没取到 / 失败）时调用方不该调本函数，直接不出横幅。
SrsDonationPromptKind? srsDonationPromptOf({
  required bool available,
  required bool contentAvailable,
  required int totalReviews,
  required int? daysSinceFirstReview,
  required SrsDonationPrefsState prefs,
  required SrsDonationRecord? donation,
  required DateTime now,
}) {
  if (donation != null &&
      donation.legacyFormat &&
      srsDonationReformatGateOpen(
        available: available,
        totalReviews: totalReviews,
        daysSinceFirstReview: daysSinceFirstReview,
        prefs: prefs,
      )) {
    return SrsDonationPromptKind.reformat;
  }
  if (donation != null &&
      srsDonationContentGateOpen(
        available: available,
        contentAvailable: contentAvailable,
        totalReviews: totalReviews,
        daysSinceFirstReview: daysSinceFirstReview,
        prefs: prefs,
      )) {
    return SrsDonationPromptKind.content;
  }
  final bool gate = srsDonationPromptGateOpen(
    available: available,
    totalReviews: totalReviews,
    daysSinceFirstReview: daysSinceFirstReview,
    prefs: prefs,
    now: now,
  );
  if (!gate) return null;
  if (donation == null) return SrsDonationPromptKind.donate;
  final int fresh = totalReviews - donation.reviews;
  final bool due =
      fresh >= srsDonationUpdateThreshold(donation.reviews) &&
      now.difference(donation.updatedAt) >= kSrsDonationUpdateInterval;
  return due ? SrsDonationPromptKind.update : null;
}

/// 捐赠偏好的读写（[PrefStore] 之上的薄层）。
class SrsDonationPrefs {
  const SrsDonationPrefs(this._prefs);

  final PrefStore _prefs;

  static DateTime? _time(Object? raw) =>
      raw is int && raw > 0 ? DateTime.fromMillisecondsSinceEpoch(raw) : null;

  SrsDonationPrefsState read() {
    return SrsDonationPrefsState(
      never:
          _prefs.getPref(kSrsDonationNeverPrefKey, defaultValue: false) == true,
      snoozeUntil: _time(
        _prefs.getPref(kSrsDonationSnoozeUntilPrefKey, defaultValue: 0),
      ),
      reformatPrompted:
          _prefs.getPref(
            kSrsDonationReformatPromptedPrefKey,
            defaultValue: false,
          ) ==
          true,
      contentChoice: switch (_prefs.getPref(
        kSrsDonationContentChoicePrefKey,
        defaultValue: 0,
      )) {
        final int i when i > 0 && i < SrsDonationContentChoice.values.length =>
          SrsDonationContentChoice.values[i],
        _ => SrsDonationContentChoice.undecided,
      },
      contentPrompted:
          _prefs.getPref(
            kSrsDonationContentPromptedPrefKey,
            defaultValue: false,
          ) ==
          true,
      contentExcludedDecks: _decks(
        _prefs.getPref(
          kSrsDonationContentExcludedDecksPrefKey,
          defaultValue: '',
        ),
      ),
    );
  }

  /// 排除牌组的 JSON 数组；坏值（手改过的偏好）按没有排除读，不抛。
  static List<String> _decks(Object? raw) {
    if (raw is! String || raw.isEmpty) return const <String>[];
    try {
      final Object? v = jsonDecode(raw);
      if (v is List) {
        return <String>[
          for (final Object? e in v)
            if (e is String) e,
        ];
      }
    } on FormatException {
      // 落到下面。
    }
    return const <String>[];
  }

  /// 词与查词数据的选择（做了选择也就处理过了已捐赠者的提示）。
  Future<void> setContentChoice(SrsDonationContentChoice choice) async {
    await _prefs.setPref(kSrsDonationContentChoicePrefKey, choice.index);
    await markContentPrompted();
  }

  /// 已捐赠者的「新增词与查词数据」提示处理过了。
  Future<void> markContentPrompted() =>
      _prefs.setPref(kSrsDonationContentPromptedPrefKey, true);

  /// 捐赠页排除的牌组（去重、排序后存）。
  Future<void> setContentExcludedDecks(Iterable<String> deckIds) =>
      _prefs.setPref(
        kSrsDonationContentExcludedDecksPrefKey,
        jsonEncode(deckIds.toSet().toList()..sort()),
      );

  /// 「以后再说」。
  Future<void> snooze(DateTime now) => _prefs.setPref(
    kSrsDonationSnoozeUntilPrefKey,
    now.add(kSrsDonationSnooze).millisecondsSinceEpoch,
  );

  /// 「不再提示」。
  Future<void> never() => _prefs.setPref(kSrsDonationNeverPrefKey, true);

  /// 「旧格式提示」处理过了（用户点过提示上的按钮，或服务端上已不是旧格式）。
  Future<void> markReformatPrompted() =>
      _prefs.setPref(kSrsDonationReformatPromptedPrefKey, true);

  /// 上传成功：清掉「以后再说」（捐赠记录本身在服务端）。
  Future<void> clearSnooze() =>
      _prefs.setPref(kSrsDonationSnoozeUntilPrefKey, 0);
}
