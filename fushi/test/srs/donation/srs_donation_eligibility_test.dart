import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/srs/donation/srs_donation_client.dart';
import 'package:fushi/src/srs/donation/srs_donation_content_recipient.dart';
import 'package:fushi/src/srs/donation/srs_donation_eligibility.dart';
import 'package:fushi/src/srs/donation/srs_donation_providers.dart';
import 'package:fushi/src/srs/srs_home_stats.dart';
import 'package:fushi_engine/foundation/pref_store.dart';

/// 服务端状态固定成给定值（不走网络）。
class _FixedStatus extends SrsDonationStatusNotifier {
  _FixedStatus(this.status);

  final SrsDonationStatus? status;
  int builds = 0;

  @override
  Future<SrsDonationStatus?> build() async {
    builds++;
    return status;
  }
}

class _MapPrefs implements PrefStore {
  final Map<String, Object?> values = <String, Object?>{};

  @override
  dynamic getPref(String key, {dynamic defaultValue}) =>
      values.containsKey(key) ? values[key] : defaultValue;

  @override
  Future<void> setPref(String key, dynamic value) async => values[key] = value;
}

void main() {
  final DateTime now = DateTime(2026, 11, 26, 12);

  SrsDonationPromptKind? prompt({
    bool available = true,
    int total = 1000,
    int? days = 14,
    SrsDonationPrefsState prefs = const SrsDonationPrefsState(),
    SrsDonationRecord? donation,
    bool contentAvailable = false,
  }) => srsDonationPromptOf(
    available: available,
    contentAvailable: contentAvailable,
    totalReviews: total,
    daysSinceFirstReview: days,
    prefs: prefs,
    donation: donation,
    now: now,
  );

  group('首次提示门槛：1000 次 / 14 天', () {
    test('正好到门槛就提示', () {
      expect(prompt(), SrsDonationPromptKind.donate);
    });
    test('复习数差一次不提示', () {
      expect(prompt(total: 999), isNull);
    });
    test('跨度差一天不提示', () {
      expect(prompt(days: 13), isNull);
    });
    test('没有复习（最早日未知）不提示', () {
      expect(prompt(days: null), isNull);
    });
    test('平台不可用（iOS）不提示', () {
      expect(prompt(available: false, total: 50000, days: 400), isNull);
    });
  });

  group('以后再说 / 不再提示', () {
    test('以后再说 30 天内不提示，到期后恢复', () async {
      final _MapPrefs store = _MapPrefs();
      final SrsDonationPrefs prefs = SrsDonationPrefs(store);
      await prefs.snooze(now);
      final SrsDonationPrefsState s = prefs.read();
      expect(s.snoozeUntil, now.add(const Duration(days: 30)));
      expect(prompt(prefs: s), isNull);
      expect(
        srsDonationPromptOf(
          available: true,
          contentAvailable: false,
          totalReviews: 1000,
          daysSinceFirstReview: 14,
          prefs: s,
          donation: null,
          now: now.add(const Duration(days: 29, hours: 23)),
        ),
        isNull,
      );
      expect(
        srsDonationPromptOf(
          available: true,
          contentAvailable: false,
          totalReviews: 1000,
          daysSinceFirstReview: 14,
          prefs: s,
          donation: null,
          now: now.add(const Duration(days: 30)),
        ),
        SrsDonationPromptKind.donate,
      );
    });

    test('不再提示：门槛再高也不出，更新提示也不出', () async {
      final _MapPrefs store = _MapPrefs();
      final SrsDonationPrefs prefs = SrsDonationPrefs(store);
      await prefs.never();
      expect(prompt(prefs: prefs.read(), total: 100000, days: 999), isNull);
      expect(
        prompt(
          prefs: prefs.read(),
          total: 100000,
          days: 999,
          donation: (
            reviews: 1000,
            cards: 10,
            updatedAt: now.subtract(const Duration(days: 400)),
            legacyFormat: false,
          ),
        ),
        isNull,
      );
    });
  });

  group('已捐过：新增 ≥ max(1000, 50%) 且距上次 ≥ 30 天才提示更新', () {
    SrsDonationRecord donated({required int reviews, required int ago}) => (
      reviews: reviews,
      cards: 10,
      updatedAt: now.subtract(Duration(days: ago)),
      legacyFormat: false,
    );

    test('阈值取 max(1000, 上次的 50%)', () {
      expect(srsDonationUpdateThreshold(0), 1000);
      expect(srsDonationUpdateThreshold(1500), 1000);
      expect(srsDonationUpdateThreshold(2000), 1000);
      expect(srsDonationUpdateThreshold(2002), 1001);
      expect(srsDonationUpdateThreshold(10000), 5000);
      expect(srsDonationUpdateThreshold(10001), 5001);
    });

    test('小库：新增 1000 即可', () {
      final SrsDonationRecord d = donated(reviews: 1200, ago: 30);
      expect(prompt(donation: d, total: 2199), isNull);
      expect(prompt(donation: d, total: 2200), SrsDonationPromptKind.update);
    });

    test('大库：新增须达上次的 50%', () {
      final SrsDonationRecord d = donated(reviews: 10000, ago: 60);
      expect(prompt(donation: d, total: 14999), isNull);
      expect(prompt(donation: d, total: 15000), SrsDonationPromptKind.update);
    });

    test('不满 30 天不提示', () {
      final SrsDonationRecord d = donated(reviews: 1000, ago: 29);
      expect(prompt(donation: d, total: 50000), isNull);
    });

    test('捐过之后不再按首次门槛提示', () {
      final SrsDonationRecord d = donated(reviews: 5000, ago: 1);
      expect(prompt(donation: d, total: 5000, days: 400), isNull);
    });
  });

  group('旧格式捐赠：提示一次「已改成不含内容的新格式」', () {
    SrsDonationRecord legacy({bool legacyFormat = true}) => (
      reviews: 5000,
      cards: 10,
      updatedAt: now.subtract(const Duration(days: 1)),
      legacyFormat: legacyFormat,
    );

    test('旧格式：出 reformat，不受「不再提示」/「以后再说」挡', () {
      expect(prompt(donation: legacy()), SrsDonationPromptKind.reformat);
      expect(
        prompt(
          donation: legacy(),
          prefs: SrsDonationPrefsState(
            never: true,
            snoozeUntil: now.add(const Duration(days: 3)),
          ),
        ),
        SrsDonationPromptKind.reformat,
      );
    });

    test('提示过一次就不再出；新格式不出', () {
      expect(
        prompt(
          donation: legacy(),
          prefs: const SrsDonationPrefsState(reformatPrompted: true),
        ),
        isNull,
      );
      expect(prompt(donation: legacy(legacyFormat: false)), isNull);
    });

    test('平台不可用不出', () {
      expect(prompt(available: false, donation: legacy()), isNull);
    });
  });

  group('词与查词数据：已捐赠者提示一次、确认前不带内容', () {
    final SrsDonationRecord donated = (
      reviews: 2900,
      cards: 300,
      updatedAt: now.subtract(const Duration(days: 1)),
      legacyFormat: false,
    );

    test('按旧文案捐过、还没选：出 content，不受「不再提示」/「以后再说」挡', () {
      expect(
        prompt(donation: donated, contentAvailable: true),
        SrsDonationPromptKind.content,
      );
      expect(
        prompt(
          donation: donated,
          contentAvailable: true,
          prefs: SrsDonationPrefsState(
            never: true,
            snoozeUntil: now.add(const Duration(days: 3)),
          ),
        ),
        SrsDonationPromptKind.content,
      );
    });

    test('收件人公钥没提交 / 选过 / 提示过 / 没捐过：不出', () {
      expect(prompt(donation: donated), isNull);
      for (final SrsDonationPrefsState p in <SrsDonationPrefsState>[
        const SrsDonationPrefsState(
          contentChoice: SrsDonationContentChoice.include,
        ),
        const SrsDonationPrefsState(
          contentChoice: SrsDonationContentChoice.exclude,
        ),
        const SrsDonationPrefsState(contentPrompted: true),
      ]) {
        expect(
          prompt(donation: donated, contentAvailable: true, prefs: p),
          isNull,
        );
      }
      expect(
        prompt(contentAvailable: true),
        SrsDonationPromptKind.donate,
        reason: '新捐赠者走普通的「了解并捐赠」，页上默认开',
      );
    });

    test('旧格式提示优先', () {
      expect(
        prompt(
          donation: (reviews: 1, cards: 1, updatedAt: now, legacyFormat: true),
          contentAvailable: true,
        ),
        SrsDonationPromptKind.reformat,
      );
    });

    test('带不带内容：新捐赠者默认带，已捐赠者 / 状态不明要明确选包含；不可用一律不带', () {
      bool inc(SrsDonationContentChoice c, {bool donated = false}) =>
          srsDonationIncludesContent(
            available: true,
            choice: c,
            donatedBefore: donated,
          );
      expect(inc(SrsDonationContentChoice.undecided), isTrue);
      expect(inc(SrsDonationContentChoice.undecided, donated: true), isFalse);
      expect(inc(SrsDonationContentChoice.include, donated: true), isTrue);
      expect(inc(SrsDonationContentChoice.exclude), isFalse);
      expect(
        srsDonationIncludesContent(
          available: false,
          choice: SrsDonationContentChoice.include,
          donatedBefore: false,
        ),
        isFalse,
      );
      expect(
        srsDonationNeedsContentDecision(
          available: true,
          choice: SrsDonationContentChoice.undecided,
          donated: true,
        ),
        isTrue,
      );
      expect(
        srsDonationNeedsContentDecision(
          available: true,
          choice: SrsDonationContentChoice.undecided,
          donated: false,
        ),
        isFalse,
      );
    });

    test('偏好读写：选择、已提示、排除牌组', () async {
      final _MapPrefs store = _MapPrefs();
      final SrsDonationPrefs prefs = SrsDonationPrefs(store);
      SrsDonationPrefsState s = prefs.read();
      expect(s.contentChoice, SrsDonationContentChoice.undecided);
      expect(s.contentPrompted, isFalse);
      expect(s.contentExcludedDecks, isEmpty);
      await prefs.setContentChoice(SrsDonationContentChoice.exclude);
      await prefs.setContentExcludedDecks(<String>['b', 'a', 'b']);
      s = prefs.read();
      expect(s.contentChoice, SrsDonationContentChoice.exclude);
      expect(s.contentPrompted, isTrue, reason: '做了选择也就处理过提示');
      expect(s.contentExcludedDecks, <String>['a', 'b']);
      store.values[kSrsDonationContentExcludedDecksPrefKey] = '{bad';
      store.values[kSrsDonationContentChoicePrefKey] = 99;
      s = prefs.read();
      expect(s.contentExcludedDecks, isEmpty);
      expect(s.contentChoice, SrsDonationContentChoice.undecided);
    });

    test('横幅接服务端状态：已捐过、有收件人、还没选 → content', () async {
      final _FixedStatus remote = _FixedStatus(
        SrsDonationStatus.donated(donated, revlogFormat: true),
      );
      final ProviderContainer c = ProviderContainer(
        overrides: <Override>[
          srsHomeStatsProvider.overrideWith(
            (Ref ref) async => SrsHomeStats(
              doneToday: 0,
              averageMsPerCard: 0,
              streak: 0,
              today: 100,
              countsByDay: const <int, int>{50: 3000},
            ),
          ),
          srsDonationPrefsProvider.overrideWithValue(
            const SrsDonationPrefsState(never: true),
          ),
          srsDonationStatusProvider.overrideWith(() => remote),
          srsDonationClockProvider.overrideWithValue(() => now),
          srsDonationContentRecipientProvider.overrideWithValue('age1test'),
        ],
      );
      addTearDown(c.dispose);
      c.listen(srsDonationPromptProvider, (_, _) {});
      await c.read(srsHomeStatsProvider.future);
      await c.read(srsDonationStatusProvider.future);
      expect(c.read(srsDonationPromptProvider), SrsDonationPromptKind.content);
    });
  });

  group('偏好读写', () {
    test('以后再说 / 清掉；不再提示；旧格式提示已处理', () async {
      final _MapPrefs store = _MapPrefs();
      final SrsDonationPrefs prefs = SrsDonationPrefs(store);
      await prefs.snooze(now);
      expect(prefs.read().snoozeUntil, now.add(kSrsDonationSnooze));
      await prefs.clearSnooze();
      SrsDonationPrefsState s = prefs.read();
      expect(s.snoozeUntil, isNull);
      expect(s.reformatPrompted, isFalse);
      await prefs.never();
      await prefs.markReformatPrompted();
      s = prefs.read();
      expect(s.never, isTrue);
      expect(s.reformatPrompted, isTrue);
    });

    test('默认值', () {
      final SrsDonationPrefsState s = SrsDonationPrefs(_MapPrefs()).read();
      expect(s.never, isFalse);
      expect(s.snoozeUntil, isNull);
      expect(s.reformatPrompted, isFalse);
    });
  });

  group('横幅判据接服务端状态（BUG：电脑上捐了、手机上照样弹）', () {
    final SrsHomeStats stats = SrsHomeStats(
      doneToday: 0,
      averageMsPerCard: 0,
      streak: 0,
      today: 100,
      countsByDay: const <int, int>{50: 3000},
    );

    ProviderContainer container(_FixedStatus remote) {
      final ProviderContainer c = ProviderContainer(
        overrides: <Override>[
          srsHomeStatsProvider.overrideWith((Ref ref) async => stats),
          // 本机偏好全是初值：等于「另一台设备」上从没在本机捐过。
          srsDonationPrefsProvider.overrideWithValue(
            const SrsDonationPrefsState(),
          ),
          srsDonationStatusProvider.overrideWith(() => remote),
          srsDonationClockProvider.overrideWithValue(() => now),
          // 这一组测「了解并捐赠 / 旧格式」两道门，与词与查词数据无关：收件人钉成不可用，
          // 不随 app 里提交的真实公钥变（有收件人时的 content 提示见上面「横幅接服务端状态」）。
          srsDonationContentRecipientProvider.overrideWithValue(null),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    Future<SrsDonationPromptKind?> settle(ProviderContainer c) async {
      c.listen(srsDonationPromptProvider, (_, _) {});
      await c.read(srsHomeStatsProvider.future);
      await c.read(srsDonationStatusProvider.future);
      return c.read(srsDonationPromptProvider);
    }

    test('服务端已有捐赠（别的设备捐的）：本机偏好为空也不出「了解并捐赠」', () async {
      final ProviderContainer c = container(
        _FixedStatus(
          SrsDonationStatus.donated((
            reviews: 2900,
            cards: 300,
            updatedAt: now.subtract(const Duration(days: 1)),
            legacyFormat: false,
          )),
        ),
      );
      expect(await settle(c), isNull);
    });

    test('服务端没有捐赠：出「了解并捐赠」', () async {
      final ProviderContainer c = container(
        _FixedStatus(const SrsDonationStatus.none()),
      );
      expect(await settle(c), SrsDonationPromptKind.donate);
    });

    test('服务端状态未知（复习库不可用 / 取失败）：不出横幅', () async {
      final ProviderContainer c = container(_FixedStatus(null));
      expect(await settle(c), isNull);
    });

    test('旧格式捐赠：「不再提示」了也去问一次服务端，出 reformat', () async {
      final _FixedStatus remote = _FixedStatus(
        SrsDonationStatus.donated((
          reviews: 2900,
          cards: 300,
          updatedAt: now.subtract(const Duration(days: 1)),
          legacyFormat: true,
        )),
      );
      final ProviderContainer c = ProviderContainer(
        overrides: <Override>[
          srsHomeStatsProvider.overrideWith((Ref ref) async => stats),
          srsDonationPrefsProvider.overrideWithValue(
            const SrsDonationPrefsState(never: true),
          ),
          srsDonationStatusProvider.overrideWith(() => remote),
          srsDonationClockProvider.overrideWithValue(() => now),
        ],
      );
      addTearDown(c.dispose);
      expect(await settle(c), SrsDonationPromptKind.reformat);
      expect(remote.builds, 1);
    });

    test('本机门没开（不再提示，旧格式提示也已处理）就不去问服务端', () async {
      final _FixedStatus remote = _FixedStatus(const SrsDonationStatus.none());
      final ProviderContainer c = ProviderContainer(
        overrides: <Override>[
          srsHomeStatsProvider.overrideWith((Ref ref) async => stats),
          srsDonationPrefsProvider.overrideWithValue(
            // 三道本机门全关：不再提示、旧格式提示已处理、词与查词数据已提示过（真实收件人下这道门也在）。
            const SrsDonationPrefsState(
              never: true,
              reformatPrompted: true,
              contentPrompted: true,
            ),
          ),
          srsDonationStatusProvider.overrideWith(() => remote),
          srsDonationClockProvider.overrideWithValue(() => now),
        ],
      );
      addTearDown(c.dispose);
      c.listen(srsDonationPromptProvider, (_, _) {});
      await c.read(srsHomeStatsProvider.future);
      expect(c.read(srsDonationPromptProvider), isNull);
      expect(remote.builds, 0);
    });
  });

  test('首页统计 → 复习总数与最早复习距今天数', () {
    final SrsHomeStats stats = SrsHomeStats(
      doneToday: 0,
      averageMsPerCard: 0,
      streak: 0,
      today: 100,
      countsByDay: const <int, int>{80: 0, 85: 600, 99: 400},
    );
    expect(stats.totalReviews, 1000);
    expect(srsDonationDaysSinceFirst(stats), 15);
    expect(
      srsDonationDaysSinceFirst(
        SrsHomeStats(doneToday: 0, averageMsPerCard: 0, streak: 0, today: 3),
      ),
      isNull,
    );
  });
}
