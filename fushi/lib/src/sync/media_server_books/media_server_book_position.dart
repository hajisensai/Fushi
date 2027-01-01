/// 本机阅读 / 收听位置 ↔ 媒体服务器书类条目的位置。纯函数，不做 IO。
///
/// ## Jellyfin 怎么记（按官方 `jellyfin` 与 `jellyfin-web` 10.10 / master 源码核过）
///
/// 服务器对每个条目只存一个整数 `PlaybackPositionTicks`、一个 `Played`、一个
/// `LastPlayedDate`，没有章节、页内或锚点字段；书的数字怎么解释由网页端的播放器定：
///
/// | 服务器上的文件 | ticks 的含义 | 换算到本机的精度 |
/// |---|---|---|
/// | EPUB | 全书比例 × 10^7（网页端按 epub.js 每 1024 字一个定位点算） | **近似**：两边数字数的口径不同，同一处会差零点几个百分点，落点可能差几屏 |
/// | CBZ 等图片包 | 图片序号（从 0 数）× 10^4 | 到页 |
/// | PDF | 页序号（从 0 数）× 10^4 | 到页 |
/// | 有声书 | 毫秒 × 10^4 | 到毫秒 |
/// | 其它文字格式（MOBI、TXT…） | 网页端打不开，不会自己写 | 按 EPUB 的口径写，同为近似 |
///
/// 「已读且没有位置」（手动标记已读、或服务器自己判定听完时 ticks 清成 0）只说明**读完过**，
/// 不是位置：本机停在哪里不受影响（[serverRecordOf]）。ticks 为 0 又没有已读 = 服务器没有
/// 记录。本机停在开头时写 1 tick：写 0 会被当成「没有位置」。
library;

import 'package:fushi_audio/fushi_audio_core.dart'
    show RemoteAudioTrack, rebaseAudiobookGlobalPositionMs;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_progress.dart';
import 'package:fushi_engine/sync/position_lww.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/sync/media_server_books/media_server_book_link.dart';

/// 服务器上的图片包格式（`.cbt` 本机目前导不进来，服务器照样按页记）。
const Set<String> kServerComicExtensions = <String>{
  '.cbz',
  '.cbr',
  '.cb7',
  '.cbt',
};

/// 服务器按什么单位给这个文件记位置：看**服务器上的**格式，与本机当书还是当漫画导入无关。
MediaServerPositionUnit mediaServerPositionUnitOfFile(String filePath) {
  final String extension = p.extension(filePath).toLowerCase();
  return extension == '.pdf' || kServerComicExtensions.contains(extension)
      ? MediaServerPositionUnit.page
      : MediaServerPositionUnit.fraction;
}

/// 比例的刻度：1.0 = 10^7。
const int kMediaServerFractionScale = 10000000;

/// 页与毫秒每单位的 ticks。
const int _kTicksPerUnit = 10000;

/// 服务器对一个条目记着的状态。
final class MediaServerBookState {
  const MediaServerBookState({
    required this.itemId,
    required this.ticks,
    required this.played,
    required this.playedAtMs,
  });

  final String itemId;
  final int ticks;
  final bool played;

  /// 服务器记的最后播放时刻（epoch 毫秒）；0 = 没有。网页端只在打开时刷新它，翻页不刷新。
  final int playedAtMs;

  /// 动过：有位置，或标过已读。
  bool get hasRecord => ticks > 0 || played;

  /// 标了已读、没有位置。
  bool get isReadMarkOnly => played && ticks == 0;

  /// 这条记录的样子：变了就是有人（别的设备、网页端、手动标记）动过。时刻不够用——网页端
  /// 翻页只改 ticks。
  String get mark => '$itemId|$ticks|${played ? 1 : 0}|$playedAtMs';
}

/// 一侧的位置，单位见 [MediaServerPositionUnit]：页 / 毫秒 / 比例刻度。
typedef MediaServerPosition = ({int value, bool atEnd});

/// 服务器一侧的位置：折算到整本之后的 [position]、所属记录 [state]。
typedef MediaServerRemotePosition = ({
  MediaServerPosition position,
  MediaServerBookState state,
});

/// 服务器一侧此刻的记录。[position] 为 null = 只标了读完，没说停在哪里。
typedef MediaServerRemoteRecord = ({
  MediaServerPosition? position,
  MediaServerBookState state,
});

/// 一条文字书 / 页式书的结构，换算比例要用。
final class MediaServerBookShape {
  const MediaServerBookShape({
    required this.paged,
    required this.sectionCount,
    required this.sectionChars,
  });

  /// 页式书（漫画 / PDF）：`sectionIndex` 是页。
  final bool paged;

  /// 页数 / 章数。
  final int sectionCount;
  final List<int> sectionChars;

  /// 这种结构的书能不能与按 [unit] 记位置的服务器条目互换。
  bool convertible(MediaServerPositionUnit unit) => paged
      ? sectionCount > 0 && unit != MediaServerPositionUnit.audio
      : sectionChars.isNotEmpty && unit == MediaServerPositionUnit.fraction;
}

/// 本机书级进度 → 服务器单位；结构不够换算（没有页数 / 章节）时为 null。
MediaServerPosition? bookPositionToServer(
  BookPosition position,
  MediaServerBookShape shape,
  MediaServerPositionUnit unit,
) {
  if (shape.paged) {
    final int pages = shape.sectionCount;
    if (pages <= 0) return null;
    final int page = position.sectionIndex.clamp(0, pages - 1);
    final bool atEnd = page == pages - 1;
    return switch (unit) {
      MediaServerPositionUnit.page => (value: page, atEnd: atEnd),
      MediaServerPositionUnit.fraction => (
        value: page * kMediaServerFractionScale ~/ pages,
        atEnd: atEnd,
      ),
      MediaServerPositionUnit.audio => null,
    };
  }
  if (unit != MediaServerPositionUnit.fraction || shape.sectionChars.isEmpty) {
    return null;
  }
  final ({int position, int duration}) progress = computeBookProgress(
    sectionChars: shape.sectionChars,
    sectionIndex: position.sectionIndex,
    charOffset: position.charOffset,
    normCharOffset: position.normCharOffset,
  );
  return (
    value: progress.position * kMediaServerFractionScale ~/ progress.duration,
    atEnd: progress.position >= progress.duration,
  );
}

/// 比例 → [count] 等份里的第几份。与 [bookPositionToServer] 的向下取整互逆：第 k 份存成
/// ⌊k·S/n⌋，补上取整丢掉的不足 n 的零头再除，恰好是 k。
int _indexAt(int fraction, int count) =>
    (fraction * count + count - 1) ~/ kMediaServerFractionScale;

/// 服务器单位 → 本机（章 / 页下标, 章内 0–10000）；换算不了时为 null。
({int sectionIndex, int normCharOffset})? serverPositionToBook(
  MediaServerPosition position,
  MediaServerBookShape shape,
  MediaServerPositionUnit unit,
) {
  if (shape.paged) {
    final int pages = shape.sectionCount;
    if (pages <= 0) return null;
    final int page = position.atEnd
        ? pages - 1
        : switch (unit) {
            MediaServerPositionUnit.page => position.value,
            MediaServerPositionUnit.fraction => _indexAt(position.value, pages),
            MediaServerPositionUnit.audio => -1,
          };
    if (page < 0) return null;
    return (sectionIndex: page.clamp(0, pages - 1), normCharOffset: 0);
  }
  final List<int> chars = shape.sectionChars;
  if (unit != MediaServerPositionUnit.fraction || chars.isEmpty) return null;
  if (position.atEnd) {
    return (sectionIndex: chars.length - 1, normCharOffset: 10000);
  }
  final int total = chars.fold<int>(0, (int a, int b) => a + b);
  // 老书没有每章字数：与 [computeBookProgress] 同样退到章级。
  if (total <= 0) {
    return (
      sectionIndex: _indexAt(
        position.value,
        chars.length,
      ).clamp(0, chars.length - 1),
      normCharOffset: 0,
    );
  }
  int remaining = (position.value * total / kMediaServerFractionScale).round();
  for (int i = 0; i < chars.length; i++) {
    if (remaining < chars[i]) {
      return (
        sectionIndex: i,
        normCharOffset: (remaining * 10000 / chars[i]).round().clamp(0, 9999),
      );
    }
    remaining -= chars[i];
  }
  return (sectionIndex: chars.length - 1, normCharOffset: 10000);
}

/// 距末尾这么近就算听完（毫秒）：播放器停在最后一帧，不会恰好等于服务器记的总长。
const int kMediaServerAudioEndSlackMs = 2000;

int _totalMs(List<RemoteAudioTrack> tracks) => tracks.last.endOffsetMs;

/// 本机全书毫秒（按 [localDurationsMs] 编码，字幕推出来的各文件时长）→ 服务器音轨时间轴。
MediaServerPosition audiobookPositionToServer(
  int localMs,
  List<int> localDurationsMs,
  List<RemoteAudioTrack> tracks,
) {
  final int total = _totalMs(tracks);
  final int value = rebaseAudiobookGlobalPositionMs(
    localMs,
    localDurationsMs,
    <int>[for (final RemoteAudioTrack t in tracks) t.durationMs],
  ).clamp(0, total);
  return (value: value, atEnd: value >= total - kMediaServerAudioEndSlackMs);
}

/// [audiobookPositionToServer] 的逆。
int serverPositionToAudiobook(
  MediaServerPosition position,
  List<int> localDurationsMs,
  List<RemoteAudioTrack> tracks,
) => rebaseAudiobookGlobalPositionMs(position.value, <int>[
  for (final RemoteAudioTrack t in tracks) t.durationMs,
], localDurationsMs);

/// 服务器一侧此刻的记录；什么都没有时为 null。
///
/// 分成多个条目的有声书：每个条目各有一份记录，取最近播放的那个（[resolvePositionLww]，
/// 与别处同一条规则），折算到整本时间轴。其中「标了已读、没有位置」的那些：
///
/// - 全部条目都这样，或最近的是最后一条 = 整本读完，没有位置；
/// - 前面没有听到一半的条目 = 顺着听完了这一条，停在它的末尾（下一条的开头）；
/// - 前面还有听到一半的 = 隔着手动标记了后面的一条，不是位置，不看它。
MediaServerRemoteRecord? serverRecordOf(
  MediaServerBookLink link,
  Map<String, MediaServerBookState> states, {
  required int nowMs,
}) {
  if (link.unit != MediaServerPositionUnit.audio) {
    final MediaServerBookState? state = states[link.itemId];
    if (state == null || !state.hasRecord) return null;
    if (state.isReadMarkOnly) return (position: null, state: state);
    final bool fraction = link.unit == MediaServerPositionUnit.fraction;
    final int value = fraction
        ? state.ticks.clamp(0, kMediaServerFractionScale)
        : state.ticks ~/ _kTicksPerUnit;
    return (
      position: (
        value: value,
        atEnd: fraction && value >= kMediaServerFractionScale,
      ),
      state: state,
    );
  }
  final bool allRead = link.tracks.every(
    (RemoteAudioTrack t) => states[t.ino]?.isReadMarkOnly ?? false,
  );
  bool halfHeardBefore = false;
  ({int value, MediaServerBookState state})? latest;
  for (final RemoteAudioTrack track in link.tracks) {
    final MediaServerBookState? state = states[track.ino];
    if (state == null || !state.hasRecord) continue;
    if (state.isReadMarkOnly && halfHeardBefore) continue;
    halfHeardBefore = halfHeardBefore || (state.ticks > 0 && !state.played);
    final int value = state.isReadMarkOnly
        ? track.endOffsetMs
        : track.startOffsetMs +
              (state.ticks ~/ _kTicksPerUnit).clamp(0, track.durationMs);
    final ({int value, MediaServerBookState state})? held = latest;
    if (held == null ||
        resolvePositionLww(
              localPositionMs: held.value,
              localUpdatedAtMs: held.state.playedAtMs,
              remotePositionMs: value,
              remoteUpdatedAtMs: state.playedAtMs,
              nowMs: nowMs,
            ).positionMs ==
            value) {
      latest = (value: value, state: state);
    }
  }
  if (latest == null) return null;
  final int total = _totalMs(link.tracks);
  return (
    position: allRead || (latest.state.isReadMarkOnly && latest.value >= total)
        ? null
        : (
            value: latest.value,
            atEnd: latest.value >= total - kMediaServerAudioEndSlackMs,
          ),
    state: latest.state,
  );
}

/// 一次写回：哪个条目写成什么样。[playedAtMs] 为 null 时不改。
typedef MediaServerBookWrite = ({
  String itemId,
  int ticks,
  bool markPlayed,
  int? playedAtMs,
});

/// 把本机位置写回服务器要发的请求；当前条目排第一。
///
/// 只会把「已读」置上，从不取消。有声书分成多个条目时，已经听过去的条目里还挂着
/// 「听到一半」的那些一并标成已听，否则服务器的「继续收听」里会留下一串半截的章。
List<MediaServerBookWrite> serverWritesFor(
  MediaServerBookLink link,
  MediaServerPosition local,
  Map<String, MediaServerBookState> states, {
  required int playedAtMs,
}) {
  int atLeastOne(int ticks) => ticks < 1 ? 1 : ticks;
  if (link.unit != MediaServerPositionUnit.audio) {
    return <MediaServerBookWrite>[
      (
        itemId: link.itemId,
        ticks: atLeastOne(
          link.unit == MediaServerPositionUnit.page
              ? local.value * _kTicksPerUnit
              : local.value,
        ),
        markPlayed: local.atEnd,
        playedAtMs: playedAtMs,
      ),
    ];
  }
  int index = link.tracks.length - 1;
  while (index > 0 && link.tracks[index].startOffsetMs > local.value) {
    index--;
  }
  final RemoteAudioTrack current = link.tracks[index];
  return <MediaServerBookWrite>[
    (
      itemId: current.ino,
      ticks: atLeastOne((local.value - current.startOffsetMs) * _kTicksPerUnit),
      markPlayed: local.atEnd,
      playedAtMs: playedAtMs,
    ),
    for (final RemoteAudioTrack passed in link.tracks.take(index))
      if (states[passed.ino] case final MediaServerBookState state
          when state.ticks > 0 && !state.played)
        (itemId: passed.ino, ticks: 0, markPlayed: true, playedAtMs: null),
  ];
}
