/// 「现在在做什么」的结构化描述：各页面 / 会话经 [PresenceHub] 上报，Discord 动态
/// （`discord_presence_controller.dart`）据此判定能不能发、发什么。与设计系统无关（纯数据）。
///
/// 页面只报**事实**（是哪部作品、第几章、第几集、是否在播），不报文案：文案、详略、
/// 名字显示方式都在 payload 组装处按设置统一决定（`discord_presence_payload.dart`），
/// 隐私判定只认 [subject]（`presence_privacy.dart`）。设计见
/// `docs/specs/2026-11-28-discord-presence.md`。
library;

import 'package:flutter/foundation.dart';

/// 动态的种类：决定 Discord 的活动类型（Playing / Watching / Listening to）、
/// 设置里「分享这些活动」的开关，以及空闲判定（阅读类看 touch，播放类看是否在播）。
enum PresenceKind {
  book,
  manga,
  video,
  music,
  audiobook,
  game,
  review;

  /// 播放类：只在播放中有效，暂停即失效；其余按空闲阈值判定。
  bool get isPlayback =>
      this == PresenceKind.video ||
      this == PresenceKind.music ||
      this == PresenceKind.audiobook;
}

/// 隐私判定用的作品身份。键与三个隐私快照（`MediaPrivacySnapshot` /
/// `MediaLockSnapshot` / `MediaNsfwSnapshot`）的入参一致，判定见 `presence_privacy.dart`。
@immutable
sealed class PresenceSubject {
  const PresenceSubject();
}

/// `epub_books` 行（书 / 漫画 / 在线漫画 / 在线小说，含带音频的 EPUB）：bookKey。
final class PresenceBookSubject extends PresenceSubject {
  const PresenceBookSubject(this.bookKey);
  final String bookKey;

  @override
  bool operator ==(Object other) =>
      other is PresenceBookSubject && other.bookKey == bookKey;
  @override
  int get hashCode => Object.hash(PresenceBookSubject, bookKey);
}

/// `srt_books` 行（字幕书 / 有声书）：uid。
final class PresenceSrtBookSubject extends PresenceSubject {
  const PresenceSrtBookSubject(this.uid);
  final String uid;

  @override
  bool operator ==(Object other) =>
      other is PresenceSrtBookSubject && other.uid == uid;
  @override
  int get hashCode => Object.hash(PresenceSrtBookSubject, uid);
}

/// 视频文件：bookUid（`video_books.uid`）。
final class PresenceVideoSubject extends PresenceSubject {
  const PresenceVideoSubject(this.bookUid);
  final String bookUid;

  @override
  bool operator ==(Object other) =>
      other is PresenceVideoSubject && other.bookUid == bookUid;
  @override
  int get hashCode => Object.hash(PresenceVideoSubject, bookUid);
}

/// 音乐：专辑 uid + 曲目 uid（任一为空就只按另一项判），外加封面来源（NSFW 封面判定用，
/// 同 `MediaNsfwSnapshot.isMusicItemNsfw`）。
final class PresenceMusicSubject extends PresenceSubject {
  const PresenceMusicSubject({
    this.albumUid,
    this.trackUid,
    this.coverPath,
    this.embeddedFromPath,
  });
  final String? albumUid;
  final String? trackUid;
  final String? coverPath;
  final String? embeddedFromPath;

  @override
  bool operator ==(Object other) =>
      other is PresenceMusicSubject &&
      other.albumUid == albumUid &&
      other.trackUid == trackUid &&
      other.coverPath == coverPath &&
      other.embeddedFromPath == embeddedFromPath;
  @override
  int get hashCode => Object.hash(
    PresenceMusicSubject,
    albumUid,
    trackUid,
    coverPath,
    embeddedFromPath,
  );
}

/// 游戏：galgames.id；[adult] = 游戏自己的成人向标记（`GalgameEntry.isNsfw`：
/// 自定义数据或刮削元数据），由上报方并入（快照只认合集继承的 NSFW）。
final class PresenceGameSubject extends PresenceSubject {
  const PresenceGameSubject(this.gameId, {required this.adult});
  final String gameId;
  final bool adult;

  @override
  bool operator ==(Object other) =>
      other is PresenceGameSubject &&
      other.gameId == gameId &&
      other.adult == adult;
  @override
  int get hashCode => Object.hash(PresenceGameSubject, gameId, adult);
}

/// 闪卡复习：没有作品身份，不受作品隐私管（只受「分享这些活动」开关管）。
final class PresenceReviewSubject extends PresenceSubject {
  const PresenceReviewSubject();

  @override
  bool operator ==(Object other) => other is PresenceReviewSubject;
  @override
  int get hashCode => (PresenceReviewSubject).hashCode;
}

/// 进度事实，按种类分型。字段都可空：上报方知道多少报多少，组装处缺什么就不写什么。
@immutable
sealed class PresenceProgress {
  const PresenceProgress();
}

/// 书：第几章 / 共几章（1 起）+ 全书进度（0..1）。
final class PresenceReadingProgress extends PresenceProgress {
  const PresenceReadingProgress({
    this.chapter,
    this.chapterCount,
    this.fraction,
  });
  final int? chapter;
  final int? chapterCount;
  final double? fraction;

  @override
  bool operator ==(Object other) =>
      other is PresenceReadingProgress &&
      other.chapter == chapter &&
      other.chapterCount == chapterCount &&
      other.fraction == fraction;
  @override
  int get hashCode =>
      Object.hash(PresenceReadingProgress, chapter, chapterCount, fraction);
}

/// 漫画：卷 / 话（显示用的原文，如 `5`、`12.5`）+ 页（1 起）/ 总页数。
final class PresenceMangaProgress extends PresenceProgress {
  const PresenceMangaProgress({
    this.volume,
    this.chapter,
    this.page,
    this.pageCount,
  });
  final String? volume;
  final String? chapter;
  final int? page;
  final int? pageCount;

  @override
  bool operator ==(Object other) =>
      other is PresenceMangaProgress &&
      other.volume == volume &&
      other.chapter == chapter &&
      other.page == page &&
      other.pageCount == pageCount;
  @override
  int get hashCode =>
      Object.hash(PresenceMangaProgress, volume, chapter, page, pageCount);
}

/// 视频：季 / 集 / 集标题（电影全空）。
final class PresenceEpisodeProgress extends PresenceProgress {
  const PresenceEpisodeProgress({this.season, this.episode, this.episodeTitle});
  final int? season;
  final int? episode;
  final String? episodeTitle;

  @override
  bool operator ==(Object other) =>
      other is PresenceEpisodeProgress &&
      other.season == season &&
      other.episode == episode &&
      other.episodeTitle == episodeTitle;
  @override
  int get hashCode =>
      Object.hash(PresenceEpisodeProgress, season, episode, episodeTitle);
}

/// 音乐：艺人 / 专辑名。
final class PresenceTrackProgress extends PresenceProgress {
  const PresenceTrackProgress({this.artist, this.album});
  final String? artist;
  final String? album;

  @override
  bool operator ==(Object other) =>
      other is PresenceTrackProgress &&
      other.artist == artist &&
      other.album == album;
  @override
  int get hashCode => Object.hash(PresenceTrackProgress, artist, album);
}

/// 有声书：第几章 / 共几章 / 章节标题。
final class PresenceAudiobookProgress extends PresenceProgress {
  const PresenceAudiobookProgress({
    this.chapter,
    this.chapterCount,
    this.chapterTitle,
  });
  final int? chapter;
  final int? chapterCount;
  final String? chapterTitle;

  @override
  bool operator ==(Object other) =>
      other is PresenceAudiobookProgress &&
      other.chapter == chapter &&
      other.chapterCount == chapterCount &&
      other.chapterTitle == chapterTitle;
  @override
  int get hashCode => Object.hash(
    PresenceAudiobookProgress,
    chapter,
    chapterCount,
    chapterTitle,
  );
}

/// 闪卡复习：牌组语言（显示名，如「日语」）+ 今天还剩几张。不报连胜 / 保持率（D7）。
final class PresenceReviewProgress extends PresenceProgress {
  const PresenceReviewProgress({this.language, this.cardsLeft});
  final String? language;
  final int? cardsLeft;

  @override
  bool operator ==(Object other) =>
      other is PresenceReviewProgress &&
      other.language == language &&
      other.cardsLeft == cardsLeft;
  @override
  int get hashCode => Object.hash(PresenceReviewProgress, language, cardsLeft);
}

/// 一条「现在在做什么」。
@immutable
class PresenceActivity {
  const PresenceActivity({
    required this.kind,
    required this.subject,
    required this.title,
    this.progress,
    this.remoteCoverUrl,
    this.remotePageUrl,
    this.startedAt,
    this.playbackPosition,
    this.playbackDuration,
    this.playing = true,
    this.studyMediaKind,
    this.studyMediaKey,
  });

  final PresenceKind kind;

  /// 隐私判定用的身份（`presence_privacy.dart` 只认它）。
  final PresenceSubject subject;

  /// 显示标题：上报方已按「标题语言」设置解析好的那个（`display_title.dart`）。
  final String title;

  final PresenceProgress? progress;

  /// 刮削来的远程封面（只收 http / https；本地路径一律不报）。
  final Uri? remoteCoverUrl;

  /// 刮削来源上这部作品的公开页面（AniDB / MAL / TMDB / VNDB / Bangumi……；只收 http / https）。
  /// 「查看作品」按钮在排行榜作品页反查不到时用它。
  final Uri? remotePageUrl;

  /// 本次开始的时间（阅读类的「已用时」）。
  final DateTime? startedAt;

  /// 播放类：当前位置与总长（画进度条）。[playing] 为 false 时这条动态不生效。
  final Duration? playbackPosition;
  final Duration? playbackDuration;
  final bool playing;

  /// 对应的 `StudyClock` 身份（mediaKind / mediaKey）：`StudyClock.touch` 经静态
  /// 出口喂给 [PresenceHub.touchStudy]，阅读类的空闲判定靠它，页面不必另外 touch。
  final String? studyMediaKind;
  final String? studyMediaKey;

  /// 换掉部分字段（给出的才换，null = 保留原值）。要把可空字段换成 null 用
  /// [withPlayback] / [withScrapedLinks]：全部字段的逐项拷贝只在 [_rebuild] 写一次，
  /// 新加字段不会被某个拷贝点漏掉。
  PresenceActivity copyWith({
    PresenceProgress? progress,
    Duration? playbackPosition,
    Duration? playbackDuration,
    bool? playing,
  }) => _rebuild(
    progress: progress ?? this.progress,
    playbackPosition: _Replace<Duration?>(
      playbackPosition ?? this.playbackPosition,
    ),
    playbackDuration: _Replace<Duration?>(
      playbackDuration ?? this.playbackDuration,
    ),
    playing: playing ?? this.playing,
  );

  /// 换上播放事实（位置 / 总长可以清成 null）。
  PresenceActivity withPlayback({
    required bool playing,
    required Duration? position,
    required Duration? duration,
  }) => _rebuild(
    playbackPosition: _Replace<Duration?>(position),
    playbackDuration: _Replace<Duration?>(duration),
    playing: playing,
  );

  /// 换上刮削来的远程封面与作品页（异步查到后补上；null = 没有）。
  PresenceActivity withScrapedLinks({
    required Uri? cover,
    required Uri? page,
  }) => _rebuild(
    remoteCoverUrl: _Replace<Uri?>(cover),
    remotePageUrl: _Replace<Uri?>(page),
  );

  /// 可空字段的「换成什么」带着自己的类型传进来（[_Replace]；不给 = 保留原值），
  /// 不经 `Object?` 哨兵再 `as` 回去——那种写法把类型检查推迟到运行期。
  PresenceActivity _rebuild({
    PresenceProgress? progress,
    _Replace<Uri?>? remoteCoverUrl,
    _Replace<Uri?>? remotePageUrl,
    _Replace<Duration?>? playbackPosition,
    _Replace<Duration?>? playbackDuration,
    bool? playing,
  }) => PresenceActivity(
    kind: kind,
    subject: subject,
    title: title,
    progress: progress ?? this.progress,
    remoteCoverUrl: remoteCoverUrl == null
        ? this.remoteCoverUrl
        : remoteCoverUrl.value,
    remotePageUrl: remotePageUrl == null
        ? this.remotePageUrl
        : remotePageUrl.value,
    startedAt: startedAt,
    playbackPosition: playbackPosition == null
        ? this.playbackPosition
        : playbackPosition.value,
    playbackDuration: playbackDuration == null
        ? this.playbackDuration
        : playbackDuration.value,
    playing: playing ?? this.playing,
    studyMediaKind: studyMediaKind,
    studyMediaKey: studyMediaKey,
  );

  @override
  bool operator ==(Object other) =>
      other is PresenceActivity &&
      other.kind == kind &&
      other.subject == subject &&
      other.title == title &&
      other.progress == progress &&
      other.remoteCoverUrl == remoteCoverUrl &&
      other.remotePageUrl == remotePageUrl &&
      other.startedAt == startedAt &&
      other.playbackPosition == playbackPosition &&
      other.playbackDuration == playbackDuration &&
      other.playing == playing &&
      other.studyMediaKind == studyMediaKind &&
      other.studyMediaKey == studyMediaKey;

  @override
  int get hashCode => Object.hash(
    kind,
    subject,
    title,
    progress,
    remoteCoverUrl,
    remotePageUrl,
    startedAt,
    playbackPosition,
    playbackDuration,
    playing,
    studyMediaKind,
    studyMediaKey,
  );
}

/// 把刮削来的封面地址收成 [PresenceActivity.remoteCoverUrl]：只认 http / https，
/// 本地路径、file://、content:// 一律返回 null（本地封面绝不上传）。
Uri? presenceRemoteCoverUrl(String? raw) => presenceRemoteUrl(raw);

/// 把一个刮削来的地址收成可以发给 Discord 的公开地址（封面 / 作品页同一判据）：只认带主机的
/// http / https，其余（本地路径、file://、content://、坏地址）一律 null。
Uri? presenceRemoteUrl(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  final Uri? uri = Uri.tryParse(raw);
  if (uri == null || !uri.hasAuthority) return null;
  return (uri.scheme == 'https' || uri.scheme == 'http') ? uri : null;
}

/// [PresenceActivity._rebuild] 的一个可空字段要换成的值（可以是 null）。
final class _Replace<T> {
  const _Replace(this.value);

  final T value;
}
