/// 年度总结（官网 fushi.moe/wrapped）的数据载荷。
///
/// 流程：官网按钮打开 `fushi://wrapped?year=&return=`（`fushi/lib/src/stats/wrapped/`），
/// app 在本机读统计中心同一份事实面（[loadStatFacts]，含复习时长）、SRS 统计窗口、
/// 制卡记录与收藏句，经 [buildYearWrapped] 汇总成几 KB 的载荷，[encodeYearWrapped]
/// 压缩后放进回跳地址的 `#` 片段（片段不随请求发给任何服务器），官网在浏览器里解开、
/// 渲染故事与分享卡片。官网只做展示层的推导（连续天数、最佳月份、人格标签……），
/// 这里只做必须读库才能得到的聚合。
///
/// 隐私：私密 / 上锁作品（[MediaPrivacySnapshot] 口径）的时长与字数照常计入总量
/// （与排行榜每日总字数同一口径：不带作品身份），但**标题不出现在载荷里**——年度作品、
/// 最长一次、第一张卡的出处、制卡最多的作品都跳过它们，收藏句来自私密作品的整句不选。
/// 上锁作品在调用方先经 `visibleStatFacts` 整行去掉（会话流 [sessions] 由调用方同口径另滤，
/// `visibleStatFacts` 不带会话流）。
///
/// 载荷字段（`v` = [kYearWrappedVersion]；改形状就升版本，官网按版本解）：
/// - `y` 年份；`years` 有学习数据的年份（新 → 旧）；`name` Profile 名（默认 Profile 为空串）
/// - `tot` [时长 ms, 字数, 页数]；`prev` 上一年时长 ms
/// - `d` 每天分钟数（向上取整；有活动但不足一分钟记 1，0 = 当天没有任何记录），长度 = 当年天数
/// - `h` 24 个小时的分钟数（复习也按本地小时计入）
/// - `c` 分类 [[类别, ms, 字数]]，类别：novel / manga / pdf / video / game / music / review
/// - `top` 时长前五的作品 [[类别, 标题, ms, 字数]]
/// - `ls` 最长的一次 [类别, 标题, ms, 'yyyy-MM-dd']（标题私密时为空串）
/// - `sp` 小说阅读速度原料 [上半年字数, 上半年 ms, 下半年字数, 下半年 ms]
/// - `lk` 查词次数；`cd` 制卡张数；`fw` 收藏词数；`fs` 收藏句数
/// - `q` 一句收藏 [正文, 出处]；`fc` 当年第一张卡 [词, 读音, 'yyyy-MM-dd', 出处]；
///   `tm` 制卡最多的作品 [标题, 张数]——没有时字段缺席
/// - `rv` 复习 [次数, ms, 答对, 计分次数]（复习模块关着 / 没复习时缺席）
/// - `lb` 本 Profile 登录的排行榜账户 [账户 id, 昵称, 编号, 头像绝对地址或空串, 公开主页地址]
///   ——没登录时缺席；官网据此预填署名、头像并链到主页（这些在排行榜上本就公开）
library;

import 'dart:convert';
import 'dart:io' show ZLibEncoder;

import 'package:fushi_audio/fushi_audio_core.dart'
    show SentenceSourceKind, sentenceSourceKindOf;
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:fushi_engine/stats/study_sessions.dart';

/// 载荷版本。官网 `public/wrapped/js/payload.js` 按它解。
const int kYearWrappedVersion = 1;

/// 年度作品最多几部。
const int kYearWrappedTopWorks = 5;

/// 作品是否私密：[kind] 是活动域种类，[key] = 书 bookKey / 视频 bookUid / 游戏 id /
/// 音乐 track uid（app 侧传 `MediaPrivacySnapshot.isActivityMediaPrivate`）。
typedef YearWrappedIsPrivate =
    bool Function(ActivityMediaKind kind, String key);

/// 复习合计（SRS 统计窗口的一年）。
typedef YearWrappedReviews = ({int count, int ms, int correct, int rated});

/// 本 Profile 登录的排行榜账户（公开资料）：[avatarUrl] / [profileUrl] 是绝对地址，
/// 没有头像时 [avatarUrl] 为空串。
typedef YearWrappedLeaderboard = ({
  String id,
  String nickname,
  int discriminator,
  String avatarUrl,
  String profileUrl,
});

String _pad2(int n) => n.toString().padLeft(2, '0');

String _dateKeyOf(DateTime d) => '${d.year}-${_pad2(d.month)}-${_pad2(d.day)}';

/// 统计事实的展示分类（与官网 `cat.*` 文案同值）。[mediaKind] 是事实 / 会话的落库种类
/// 串，按 [ActivityMediaKind] 登记解析（复习另有 [kStatMediaReview]）。
String yearWrappedCategory(String mediaKind, String format) {
  if (mediaKind == kStatMediaReview) return 'review';
  return switch (ActivityMediaKind.tryParse(mediaKind)) {
    ActivityMediaKind.book =>
      format == 'manga'
          ? 'manga'
          : format == 'pdf'
          ? 'pdf'
          : 'novel',
    final ActivityMediaKind kind => kind.dbValue,
    null => 'other',
  };
}

/// 事实 / 会话（落库种类串 + mediaKey）是否属于私密作品；复习与未知种类不挂作品。
bool _activityPrivate(
  YearWrappedIsPrivate isPrivate,
  String mediaKind,
  String mediaKey,
) {
  final ActivityMediaKind? kind = ActivityMediaKind.tryParse(mediaKind);
  return kind != null && isPrivate(kind, mediaKey);
}

/// 收藏句 / 制卡记录的来源 → 出处作品的活动域种类（穷尽 switch：加来源时编译期逼着定
/// 归属）。书内 / 有声书 / 歌词模式 / 漫画的出处身份都是 bookKey；网页视频的身份是网址，
/// 不是本地作品，不挂私密。未知 / 缺省来源按 [sentenceSourceKindOf] 回退书（宁可多藏）。
ActivityMediaKind? _activityKindOfSource(String source) =>
    switch (sentenceSourceKindOf(source)) {
      SentenceSourceKind.book ||
      SentenceSourceKind.audiobook ||
      SentenceSourceKind.lyrics ||
      SentenceSourceKind.manga => ActivityMediaKind.book,
      SentenceSourceKind.video => ActivityMediaKind.video,
      SentenceSourceKind.game => ActivityMediaKind.game,
      SentenceSourceKind.music => ActivityMediaKind.music,
      SentenceSourceKind.web => null,
    };

bool _sourcePrivate(
  YearWrappedIsPrivate isPrivate,
  String source,
  String? key,
) {
  final ActivityMediaKind? kind = _activityKindOfSource(source);
  return kind != null && key != null && key.isNotEmpty && isPrivate(kind, key);
}

/// 收藏句的统计日（v166 前的老行没有 dateKey，按收藏时刻的本地日期）。
String _favoriteDateKey(FavoriteSentenceRow r) =>
    r.dateKey ?? _dateKeyOf(DateTime.fromMicrosecondsSinceEpoch(r.createdAtUs));

/// 挑一句「最像一句话」的收藏：长度适中优先。
int _quoteScore(String text) {
  final int len = text.trim().runes.length;
  if (len < 6) return len;
  return 100 - (len - 28).abs();
}

/// 汇总 [year] 的载荷。[facts] 是统计中心同口径的全量事实面（已去掉上锁作品）；
/// [sessions] 是同口径的会话流；[resetHour] 是统计日的重置整点（会话按它落到统计日）。
Map<String, Object?> buildYearWrapped({
  required StatFacts facts,
  required List<StudySession> sessions,
  required int year,
  required int resetHour,
  required YearWrappedIsPrivate isPrivate,
  required List<MinedSentenceMeta> mined,
  required List<FavoriteSentenceRow> favoriteSentences,
  required String profileName,
  YearWrappedReviews? reviews,
  YearWrappedLeaderboard? leaderboard,
}) {
  final String prefix = '$year-';
  final String prevPrefix = '${year - 1}-';
  final DateTime jan1 = DateTime.utc(year);
  final int dayCount = DateTime.utc(year + 1).difference(jan1).inDays;
  final List<int> dayMs = List<int>.filled(dayCount, 0);
  final List<bool> dayActive = List<bool>.filled(dayCount, false);
  final List<int> hourMs = List<int>.filled(24, 0);
  final Map<String, List<int>> cats = <String, List<int>>{};
  final Map<String, _Work> works = <String, _Work>{};
  final List<int> speed = List<int>.filled(4, 0);
  int totalMs = 0;
  int chars = 0;
  int pages = 0;
  int prevMs = 0;

  int dayIndex(String dateKey) => DateTime.utc(
    int.parse(dateKey.substring(0, 4)),
    int.parse(dateKey.substring(5, 7)),
    int.parse(dateKey.substring(8, 10)),
  ).difference(jan1).inDays;

  for (final StatFact f in facts.daily) {
    if (f.dateKey.startsWith(prevPrefix)) prevMs += f.ms;
    if (!f.dateKey.startsWith(prefix)) continue;
    totalMs += f.ms;
    chars += f.chars;
    pages += f.pages;
    final int i = dayIndex(f.dateKey);
    if (i >= 0 && i < dayCount) {
      dayMs[i] += f.ms;
      if (f.ms > 0 || f.chars > 0 || f.pages > 0) dayActive[i] = true;
    }
    final String cat = yearWrappedCategory(f.mediaKind, f.format);
    final List<int> c = cats.putIfAbsent(cat, () => <int>[0, 0]);
    c[0] += f.ms;
    c[1] += f.chars;
    if (cat == 'novel' && f.ms > 0 && f.chars > 0) {
      final int half = int.parse(f.dateKey.substring(5, 7)) <= 6 ? 0 : 2;
      speed[half] += f.chars;
      speed[half + 1] += f.ms;
    }
    if (f.isReview) continue;
    if (_activityPrivate(isPrivate, f.mediaKind, f.mediaKey)) continue;
    final String id = '${f.mediaKind}\u0000${f.identityKey}';
    final _Work w = works.putIfAbsent(id, () => _Work(cat, f.title));
    w.ms += f.ms;
    w.chars += f.chars;
    if (w.title.isEmpty) w.title = f.title;
  }
  for (final StatFact f in facts.hourly) {
    if (f.dateKey.startsWith(prefix) && f.hour >= 0 && f.hour < 24) {
      hourMs[f.hour] += f.ms;
    }
  }

  // 最长的一次（会话流按统计日落年；游戏会话以游玩会话为骨架，已在流里）。
  StudySession? longest;
  String longestDate = '';
  for (final StudySession s in sessions) {
    final String date = _dateKeyOf(
      DateTime.fromMillisecondsSinceEpoch(
        s.startAt,
      ).subtract(Duration(hours: resetHour)),
    );
    if (!date.startsWith(prefix)) continue;
    if (longest == null || s.durationMs > longest.durationMs) {
      longest = s;
      longestDate = date;
    }
  }

  // 查词 / 制卡 / 收藏（计数面不分 Profile，与统计中心一致）。
  final StatCounterFacts counters = facts.counters;
  int lookups = 0;
  for (final LookupMiningCounterRow r in counters.lookupCounters) {
    if (r.dateKey.startsWith(prefix)) lookups += r.lookupCount;
  }
  int cards = 0;
  for (final MiningStatisticRow r in counters.mining) {
    if (r.dateKey.startsWith(prefix)) cards += r.count;
  }
  final int favoriteWords = counters.favoriteWords
      .where((FavoriteWordRow r) => r.dateKey.startsWith(prefix))
      .length;
  final List<FavoriteSentenceRow> yearSentences = <FavoriteSentenceRow>[
    for (final FavoriteSentenceRow r in favoriteSentences)
      if (_favoriteDateKey(r).startsWith(prefix) &&
          r.sentence.trim().isNotEmpty)
        r,
  ];
  FavoriteSentenceRow? quote;
  for (final FavoriteSentenceRow r in yearSentences) {
    if (_sourcePrivate(isPrivate, r.source, r.bookKey)) continue;
    if (quote == null ||
        _quoteScore(r.sentence) > _quoteScore(quote.sentence)) {
      quote = r;
    }
  }

  final List<MinedSentenceMeta> yearMined =
      <MinedSentenceMeta>[
        for (final MinedSentenceMeta m in mined)
          if (m.dateKey.startsWith(prefix) && m.expression.isNotEmpty) m,
      ]..sort(
        (MinedSentenceMeta a, MinedSentenceMeta b) =>
            a.createdAt.compareTo(b.createdAt),
      );
  final MinedSentenceMeta? first = yearMined.isEmpty ? null : yearMined.first;
  final Map<String, int> minedByTitle = <String, int>{};
  for (final MinedSentenceMeta m in yearMined) {
    final String title = m.documentTitle ?? '';
    if (title.isEmpty || _sourcePrivate(isPrivate, m.source, m.bookKey)) {
      continue;
    }
    minedByTitle[title] = (minedByTitle[title] ?? 0) + 1;
  }
  MapEntry<String, int>? topMined;
  for (final MapEntry<String, int> e in minedByTitle.entries) {
    if (topMined == null || e.value > topMined.value) topMined = e;
  }

  final List<_Work> top =
      works.values.where((_Work w) => w.ms > 0 || w.chars > 0).toList()
        ..sort((_Work a, _Work b) {
          final int byMs = b.ms.compareTo(a.ms);
          return byMs != 0 ? byMs : b.chars.compareTo(a.chars);
        });
  final List<MapEntry<String, List<int>>> catList =
      cats.entries
          .where(
            (MapEntry<String, List<int>> e) => e.value[0] > 0 || e.value[1] > 0,
          )
          .toList()
        ..sort(
          (MapEntry<String, List<int>> a, MapEntry<String, List<int>> b) =>
              b.value[0].compareTo(a.value[0]),
        );
  final Set<String> years = <String>{
    for (final StatFact f in facts.daily)
      if ((f.ms > 0 || f.chars > 0 || f.pages > 0) && f.dateKey.length >= 4)
        f.dateKey.substring(0, 4),
  };

  String longestTitle = '';
  if (longest != null &&
      !_activityPrivate(isPrivate, longest.mediaKind, longest.mediaKey)) {
    longestTitle = longest.title;
  }

  return <String, Object?>{
    'v': kYearWrappedVersion,
    'y': year,
    'years': (years.toList()..sort()).reversed.map(int.parse).toList(),
    'name': profileName,
    'tot': <int>[totalMs, chars, pages],
    'prev': prevMs,
    'd': <int>[
      for (int i = 0; i < dayCount; i++)
        dayMs[i] > 0
            ? (dayMs[i] + 59999) ~/ 60000
            : dayActive[i]
            ? 1
            : 0,
    ],
    'h': <int>[for (final int ms in hourMs) (ms + 59999) ~/ 60000],
    'c': <List<Object>>[
      for (final MapEntry<String, List<int>> e in catList)
        <Object>[e.key, e.value[0], e.value[1]],
    ],
    'top': <List<Object>>[
      for (final _Work w in top.take(kYearWrappedTopWorks))
        <Object>[w.cat, w.title, w.ms, w.chars],
    ],
    if (longest != null)
      'ls': <Object>[
        yearWrappedCategory(longest.mediaKind, longest.format),
        longestTitle,
        longest.durationMs,
        longestDate,
      ],
    'sp': speed,
    'lk': lookups,
    'cd': cards,
    'fw': favoriteWords,
    'fs': yearSentences.length,
    if (quote != null) 'q': <String>[quote.sentence.trim(), quote.bookTitle],
    if (first != null)
      'fc': <String>[
        first.expression,
        first.reading,
        first.dateKey,
        _sourcePrivate(isPrivate, first.source, first.bookKey)
            ? ''
            : (first.documentTitle ?? ''),
      ],
    if (topMined != null) 'tm': <Object>[topMined.key, topMined.value],
    if (reviews != null && reviews.count > 0)
      'rv': <int>[reviews.count, reviews.ms, reviews.correct, reviews.rated],
    if (leaderboard != null)
      'lb': <Object>[
        leaderboard.id,
        leaderboard.nickname,
        leaderboard.discriminator,
        leaderboard.avatarUrl,
        leaderboard.profileUrl,
      ],
  };
}

class _Work {
  _Work(this.cat, this.title);
  final String cat;
  String title;
  int ms = 0;
  int chars = 0;
}

/// 载荷 → URL 片段值：JSON → raw deflate → base64url（无填充）。官网用
/// `DecompressionStream('deflate-raw')` 解。
String encodeYearWrapped(Map<String, Object?> payload) {
  final List<int> deflated = ZLibEncoder(
    raw: true,
    level: 9,
  ).convert(utf8.encode(jsonEncode(payload)));
  return base64Url.encode(deflated).replaceAll('=', '');
}
