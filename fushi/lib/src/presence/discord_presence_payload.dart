/// 把一条 [PresenceActivity] 按用户设置组装成 Discord 的 `activity` 对象（纯函数，
/// 与设计系统无关）。隐私闸（`presence_privacy.dart`）在它之前，这里只管「发什么」。
///
/// 规则（`docs/specs/2026-11-28-discord-presence.md` D3 / D6 / D7 / D8）：
/// - 活动类型：书 / 漫画 / 游戏 / 复习 = Playing（Discord 没有 Reading），音乐 / 有声书 =
///   Listening，视频 = Watching；
/// - 详略：`full` 标题 + 进度、`title` 只有标题、`kind` 只说在做哪类事（不带标题，封面也不发）；
/// - 名字：`fushi` 用应用注册名（不发 `name`）、`title` 把作品标题当名字（Fushi 只剩角标）、
///   `none` 用中性说法且不带任何 Fushi 图；
/// - 封面只发 http(s) 刮削 URL，没有就用应用图；复习不发连胜 / 保持率；
/// - 按钮（D6，维护者 2026-12-14 改拍）：最多两个，只有别人看得到。① 有排行榜账户 =
///   「我的主页」（`/u/<id>`），没有 = 「获取 Fushi」（官网下载页）；② 标题显示时 =
///   「查看作品」，优先排行榜作品页（`/w/<id>`），反查不到退回刮削源条目页。名字为
///   「都不显示」时不放任何指向 Fushi 站点的按钮（只剩刮削源条目页）。
/// 不写的字段一律不进对象（不是写空串）。
library;

import 'package:flutter/foundation.dart' show immutable;

import 'package:fushi/src/presence/presence_activity.dart';
import 'package:fushi/src/utils/misc/official_links.dart';

/// 「显示多少」（设置 `discord_presence_detail`）。
enum DiscordPresenceDetail {
  full,
  title,
  kind;

  static DiscordPresenceDetail parse(String? raw) =>
      DiscordPresenceDetail.values.firstWhere(
        (DiscordPresenceDetail v) => v.name == raw,
        orElse: () => full,
      );
}

/// 「状态里的名字」（设置 `discord_presence_name`）。
enum DiscordPresenceName {
  fushi,
  title,
  none;

  static DiscordPresenceName parse(String? raw) =>
      DiscordPresenceName.values.firstWhere(
        (DiscordPresenceName v) => v.name == raw,
        orElse: () => fushi,
      );
}

/// 组装 payload 用到的设置（与偏好键一一对应，见 spec「设置」表）。
class DiscordPresenceSettings {
  const DiscordPresenceSettings({
    this.enabled = true,
    this.detail = DiscordPresenceDetail.full,
    this.name = DiscordPresenceName.fushi,
    this.kindsOff = const <PresenceKind>{},
    this.showCover = true,
    this.showElapsed = true,
    this.showButtons = true,
  });

  final bool enabled;
  final DiscordPresenceDetail detail;
  final DiscordPresenceName name;
  final Set<PresenceKind> kindsOff;
  final bool showCover;
  final bool showElapsed;

  /// 状态下面放「我的主页 / 获取 Fushi」「查看作品」按钮。
  final bool showButtons;

  @override
  bool operator ==(Object other) =>
      other is DiscordPresenceSettings &&
      other.enabled == enabled &&
      other.detail == detail &&
      other.name == name &&
      other.kindsOff.length == kindsOff.length &&
      other.kindsOff.containsAll(kindsOff) &&
      other.showCover == showCover &&
      other.showElapsed == showElapsed &&
      other.showButtons == showButtons;

  @override
  int get hashCode => Object.hash(
    enabled,
    detail,
    name,
    Object.hashAllUnordered(kindsOff),
    showCover,
    showElapsed,
    showButtons,
  );
}

/// 按钮用到的、payload 之外反查来的链接（生产 = 排行榜服务，见
/// `discord_presence_wiring.dart`）。都是公开网页，可空。
@immutable
class DiscordPresenceLinks {
  const DiscordPresenceLinks({this.profile, this.leaderboardWork});

  static const DiscordPresenceLinks none = DiscordPresenceLinks();

  /// 自己的排行榜公开主页；没有排行榜账户为 null。
  final Uri? profile;

  /// 当前作品的排行榜公开作品页；作品没同步上去 / 不在书架上为 null。
  final Uri? leaderboardWork;

  @override
  bool operator ==(Object other) =>
      other is DiscordPresenceLinks &&
      other.profile == profile &&
      other.leaderboardWork == leaderboardWork;

  @override
  int get hashCode => Object.hash(profile, leaderboardWork);
}

/// payload 里给好友看的文案（app 端从 i18n 取，测试里直接给）。
class DiscordPresenceStrings {
  const DiscordPresenceStrings({
    required this.neutralName,
    required this.activityLine,
    required this.chapter,
    required this.chapterOf,
    required this.volume,
    required this.page,
    required this.pageOf,
    required this.seasonEpisode,
    required this.episode,
    required this.byArtist,
    required this.cardsLeft,
    required this.appName,
    required this.buttonProfile,
    required this.buttonGetApp,
    required this.buttonWork,
  });

  /// 名字设为「都不显示」时用的中性名字（跟在 Playing / Watching / Listening to 后面），
  /// 如「a video」「music」。
  final String Function(PresenceKind kind) neutralName;

  /// 详略为「只说在做哪类事」时的那一行，如「Reading a book」「Watching a video」。
  final String Function(PresenceKind kind) activityLine;

  final String Function(String chapter) chapter;
  final String Function(int chapter, int count) chapterOf;
  final String Function(String volume) volume;
  final String Function(int page) page;
  final String Function(int page, int count) pageOf;
  final String Function(int season, int episode) seasonEpisode;
  final String Function(int episode) episode;
  final String Function(String artist) byArtist;
  final String Function(int count) cardsLeft;

  /// 小角标的悬停文字（名字不是「都不显示」时）。
  final String appName;

  /// 按钮文字：「我的主页」「获取 Fushi」「查看作品」。
  final String buttonProfile;
  final String buttonGetApp;
  final String buttonWork;
}

/// Discord 应用里上传的图片键（维护者在 Developer Portal 上传，见 spec「待验证」）。
abstract final class DiscordPresenceAssets {
  static const String appLogo = 'fushi_logo';
  static String kindIcon(PresenceKind kind) => 'mode_${kind.name}';
}

/// Discord 活动类型（`ActivityType`）。
int discordActivityType(PresenceKind kind) => switch (kind) {
  PresenceKind.music || PresenceKind.audiobook => 2,
  PresenceKind.video => 3,
  PresenceKind.book ||
  PresenceKind.manga ||
  PresenceKind.game ||
  PresenceKind.review => 0,
};

/// Discord 对 details / state / name / 图片文字的长度要求（UTF-16 码元）。
const int _kMinText = 2;
const int _kMaxText = 128;

/// Discord 按钮：文字 1–32、地址 1–512（UTF-16 码元）。
const int _kMaxButtonLabel = 32;
const int _kMaxButtonUrl = 512;

/// 组一个按钮；地址超长（Discord 会整条拒收）就不放。
Map<String, String>? _button(String label, Uri? url) {
  if (url == null) return null;
  final String href = url.toString();
  if (href.length > _kMaxButtonUrl) return null;
  final String text = label.trim();
  if (text.isEmpty) return null;
  return <String, String>{
    'label': text.length > _kMaxButtonLabel
        ? '${text.substring(0, _kMaxButtonLabel - 1)}…'
        : text,
    'url': href,
  };
}

/// 裁到 Discord 接受的长度：超长截断加省略号，过短（单字标题）补一个零宽空格。
String _fit(String text) {
  final String trimmed = text.trim();
  if (trimmed.length > _kMaxText) {
    return '${trimmed.substring(0, _kMaxText - 1)}…';
  }
  if (trimmed.length < _kMinText) return '$trimmed​';
  return trimmed;
}

/// 进度那一行（只在详略为 full 时用）；没有可说的返回 null。
String? _progressLine(PresenceActivity a, DiscordPresenceStrings s) {
  final List<String> parts = <String>[];
  switch (a.progress) {
    case PresenceReadingProgress(
      :final int? chapter,
      :final int? chapterCount,
      :final double? fraction,
    ):
      if (chapter != null) {
        parts.add(
          chapterCount != null && chapterCount >= chapter
              ? s.chapterOf(chapter, chapterCount)
              : s.chapter('$chapter'),
        );
      }
      if (fraction != null && fraction.isFinite) {
        parts.add('${(fraction.clamp(0, 1) * 100).round()}%');
      }
    case PresenceMangaProgress(
      :final String? volume,
      :final String? chapter,
      :final int? page,
      :final int? pageCount,
    ):
      if (volume != null && volume.isNotEmpty) parts.add(s.volume(volume));
      if (chapter != null && chapter.isNotEmpty) parts.add(s.chapter(chapter));
      if (page != null) {
        parts.add(
          pageCount != null && pageCount >= page
              ? s.pageOf(page, pageCount)
              : s.page(page),
        );
      }
    case PresenceEpisodeProgress(
      :final int? season,
      :final int? episode,
      :final String? episodeTitle,
    ):
      if (episode != null) {
        parts.add(
          season != null
              ? s.seasonEpisode(season, episode)
              : s.episode(episode),
        );
      }
      if (episodeTitle != null && episodeTitle.trim().isNotEmpty) {
        parts.add(episodeTitle.trim());
      }
    case PresenceTrackProgress(:final String? artist):
      if (artist != null && artist.trim().isNotEmpty) {
        parts.add(s.byArtist(artist.trim()));
      }
    case PresenceAudiobookProgress(
      :final int? chapter,
      :final int? chapterCount,
      :final String? chapterTitle,
    ):
      if (chapter != null) {
        parts.add(
          chapterCount != null && chapterCount >= chapter
              ? s.chapterOf(chapter, chapterCount)
              : s.chapter('$chapter'),
        );
      }
      if (chapterTitle != null && chapterTitle.trim().isNotEmpty) {
        parts.add(chapterTitle.trim());
      }
    case PresenceReviewProgress(:final String? language, :final int? cardsLeft):
      if (language != null && language.trim().isNotEmpty) {
        parts.add(language.trim());
      }
      if (cardsLeft != null && cardsLeft >= 0) {
        parts.add(s.cardsLeft(cardsLeft));
      }
    case null:
      break;
  }
  return parts.isEmpty ? null : parts.join(' · ');
}

/// 组装 `activity` 对象。调用方已经过隐私闸与「开关 / 种类」判定。
Map<String, Object?> buildDiscordActivity(
  PresenceActivity a,
  DiscordPresenceSettings settings,
  DiscordPresenceStrings s, {
  required DateTime now,
  DiscordPresenceLinks links = DiscordPresenceLinks.none,
}) {
  final bool showTitle = settings.detail != DiscordPresenceDetail.kind;
  final bool showProgress = settings.detail == DiscordPresenceDetail.full;
  final bool neutral = settings.name == DiscordPresenceName.none;
  final bool hasTitle = a.title.trim().isNotEmpty;

  // 名字：null = 用应用注册名（Fushi）。
  final String? name = switch (settings.name) {
    DiscordPresenceName.fushi => null,
    DiscordPresenceName.title =>
      showTitle && hasTitle ? a.title : s.neutralName(a.kind),
    DiscordPresenceName.none => s.neutralName(a.kind),
  };
  final bool nameIsTitle =
      name != null && showTitle && hasTitle && name == a.title;

  String? details;
  String? state;
  final String? progress = showProgress ? _progressLine(a, s) : null;
  if (!showTitle || !hasTitle) {
    // 只说在做哪类事（名字已经是中性说法时就不再重复一行）；本来就没有标题的（复习）
    // 进度照样跟在下面，详略为 kind 时 progress 本就是 null。
    final String? line = neutral ? null : s.activityLine(a.kind);
    details = line ?? progress;
    state = line == null ? null : progress;
  } else if (nameIsTitle) {
    details = progress;
  } else {
    details = a.title;
    state = progress;
  }

  final Map<String, Object?> assets = <String, Object?>{};
  final Uri? cover = settings.showCover && showTitle ? a.remoteCoverUrl : null;
  if (cover != null) {
    assets['large_image'] = cover.toString();
    final String? albumText = switch (a.progress) {
      PresenceTrackProgress(:final String? album)
          when showProgress && album != null && album.trim().isNotEmpty =>
        album,
      _ => null,
    };
    if (albumText != null) {
      assets['large_text'] = _fit(albumText);
    } else if (hasTitle) {
      assets['large_text'] = _fit(a.title);
    }
  } else if (!neutral) {
    assets['large_image'] = DiscordPresenceAssets.appLogo;
  }
  if (!neutral) {
    assets['small_image'] = DiscordPresenceAssets.kindIcon(a.kind);
    assets['small_text'] = s.appName;
  }

  Map<String, Object?>? timestamps;
  if (a.kind.isPlayback) {
    final Duration? position = a.playbackPosition;
    final Duration? duration = a.playbackDuration;
    if (position != null) {
      final DateTime start = now.subtract(position);
      timestamps = <String, Object?>{
        'start': start.millisecondsSinceEpoch ~/ 1000,
        if (duration != null && duration > position)
          'end': start.add(duration).millisecondsSinceEpoch ~/ 1000,
      };
    }
  } else if (settings.showElapsed && a.startedAt != null) {
    timestamps = <String, Object?>{
      'start': a.startedAt!.millisecondsSinceEpoch ~/ 1000,
    };
  }

  final List<Map<String, String>> buttons = <Map<String, String>>[
    if (settings.showButtons)
      ...<Map<String, String>?>[
        if (!neutral)
          links.profile != null
              ? _button(s.buttonProfile, links.profile)
              : _button(s.buttonGetApp, Uri.parse(kOfficialDownloadPageUrl)),
        if (showTitle && hasTitle)
          _button(
            s.buttonWork,
            (neutral ? null : links.leaderboardWork) ?? a.remotePageUrl,
          ),
      ].nonNulls,
  ];

  return <String, Object?>{
    'type': discordActivityType(a.kind),
    if (name != null) 'name': _fit(name),
    if (name != null) 'status_display_type': 0,
    if (details != null) 'details': _fit(details),
    if (state != null) 'state': _fit(state),
    if (assets.isNotEmpty) 'assets': assets,
    if (timestamps != null) 'timestamps': timestamps,
    if (buttons.isNotEmpty) 'buttons': buttons,
  };
}
