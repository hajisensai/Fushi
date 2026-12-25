/// 「接着往下找」：按书架上各系列读到哪，算出下一卷该找第几卷。
///
/// 只用本地事实（书名、阅读位置、最近阅读时刻），不联网、不猜作品有没有出到那一卷。
/// 系列与卷号一律取 [parseBookSeriesKey]，没写卷号的第 1 卷由
/// [impliedFirstVolumeSeries] 认回；已读判据取 [BookContinueFacts.status]。
///
/// 规则：
/// - 锚点 = 这套书里最近读过（在读或读完）的那一卷；一卷都没开读的系列不出。
/// - 从锚点往后逐卷走：下一卷已经在书架上且读完了就继续往后；在书架上还没读完就
///   不出——该读的是书架上那一卷，不用去找。走到第一个书架上没有的卷就是结果，所以
///   中间缺卷时给的是缺的那一卷。
/// - 分册：上 → 下（同系列出现过中卷时 上 → 中），中 → 下，下 → 下一卷；没有卷号的
///   上下册读完下册后没有「下一卷」可推，不出。
/// - 话号、特典册、认不出卷号的书不参与。
library;

import 'package:fushi/src/media/collections/book_continue.dart';
import 'package:fushi_engine/media/collections/book_series_key.dart';
import 'package:fushi_engine/media/collections/shelf_sort.dart'
    show ShelfReadStatus;
import 'package:meta/meta.dart';

/// 大于它的结尾数字是年份 / 画集编号这类，不是卷号。
const num _kMaxVolume = 999;

/// 系列里的一个卷位：卷号 + 分册（0 无、1 上、2 中、3 下）。
typedef BookVolumeSlot = ({num? volume, int split});

/// 参与计算的一本书。
@immutable
class NextVolumeBook<T> {
  const NextVolumeBook({
    required this.item,
    required this.title,
    required this.facts,
  });

  final T item;

  /// 书架上显示的书名。
  final String title;
  final BookContinueFacts facts;
}

/// 一套书的下一卷。
@immutable
class NextVolumeSuggestion<T> {
  const NextVolumeSuggestion({
    required this.anchor,
    required this.anchorSlot,
    required this.seriesTitle,
    required this.next,
  });

  /// 最近读过的那一卷（封面与「读到哪」取它）。
  final NextVolumeBook<T> anchor;
  final BookVolumeSlot anchorSlot;
  final String seriesTitle;
  final BookVolumeSlot next;

  /// 「作品名 + 卷号」：既是标题也是搜索词。
  String get query => '$seriesTitle ${bookVolumeSlotLabel(next)}';
}

/// 卷位的写法：`26`、`2.5`、`上`、`3 下`。
String bookVolumeSlotLabel(BookVolumeSlot slot) => <String>[
  if (slot.volume case final num volume)
    volume == volume.truncate() ? '${volume.truncate()}' : '$volume',
  if (slot.split > 0) const <String>['', '上', '中', '下'][slot.split],
].join(' ');

class _Member<T> {
  const _Member(this.book, this.slot, this.seriesTitle);

  final NextVolumeBook<T> book;
  final BookVolumeSlot slot;
  final String seriesTitle;
}

/// 每套书至多一条，按最近阅读时刻倒序。
List<NextVolumeSuggestion<T>> nextVolumeSuggestions<T>(
  Iterable<NextVolumeBook<T>> books,
) {
  final List<NextVolumeBook<T>> all = books.toList(growable: false);
  final List<BookSeriesKey?> keys = <BookSeriesKey?>[
    for (final NextVolumeBook<T> book in all) parseBookSeriesKey(book.title),
  ];
  final Map<int, String> impliedFirst = impliedFirstVolumeSeries(keys);
  final Map<String, List<_Member<T>>> series = <String, List<_Member<T>>>{};
  // 系列名只取写了卷号的成员的（隐含第 1 卷的书名带副标题）。
  final Map<String, String> titles = <String, String>{};
  for (int i = 0; i < all.length; i++) {
    final BookSeriesKey? key = keys[i];
    if (key == null || key.bonus || key.episode != null) continue;
    final String? implied = impliedFirst[i];
    final num? volume = implied != null ? 1 : key.volume;
    if (volume == null && key.split == 0) continue;
    if (volume != null && volume > _kMaxVolume) continue;
    final String id = implied ?? key.key;
    if (implied == null) {
      titles.putIfAbsent(id, () => readableSeriesTitle(key.seriesTitle));
    }
    (series[id] ??= <_Member<T>>[]).add(
      _Member<T>(all[i], (volume: volume, split: key.split), key.seriesTitle),
    );
  }

  final List<NextVolumeSuggestion<T>> out = <NextVolumeSuggestion<T>>[];
  for (final MapEntry<String, List<_Member<T>>> entry in series.entries) {
    final _Member<T>? anchor = _anchorOf(entry.value);
    if (anchor == null) continue;
    final BookVolumeSlot? next = _firstMissingAfter(anchor.slot, entry.value);
    if (next == null) continue;
    out.add(
      NextVolumeSuggestion<T>(
        anchor: anchor.book,
        anchorSlot: anchor.slot,
        seriesTitle: titles[entry.key] ?? anchor.seriesTitle,
        next: next,
      ),
    );
  }
  return out..sort(
    (NextVolumeSuggestion<T> a, NextVolumeSuggestion<T> b) =>
        b.anchor.facts.readAt.compareTo(a.anchor.facts.readAt),
  );
}

_Member<T>? _anchorOf<T>(List<_Member<T>> members) {
  _Member<T>? best;
  for (final _Member<T> m in members) {
    if (m.book.facts.status == ShelfReadStatus.unread) continue;
    final _Member<T>? current = best;
    if (current == null) {
      best = m;
      continue;
    }
    final int byTime = m.book.facts.readAt.compareTo(current.book.facts.readAt);
    // 没有阅读时刻（手动标记读完）的几卷并列时取卷位最靠后的。
    if (byTime > 0 || (byTime == 0 && _compare(m.slot, current.slot) > 0)) {
      best = m;
    }
  }
  return best;
}

int _compare(BookVolumeSlot a, BookVolumeSlot b) {
  final int byVolume = (a.volume ?? 0).compareTo(b.volume ?? 0);
  return byVolume != 0 ? byVolume : a.split.compareTo(b.split);
}

BookVolumeSlot? _firstMissingAfter<T>(
  BookVolumeSlot anchor,
  List<_Member<T>> members,
) {
  final bool hasMiddle = members.any((_Member<T> m) => m.slot.split == 2);
  BookVolumeSlot? slot = _next(anchor, hasMiddle: hasMiddle);
  while (slot != null) {
    final BookVolumeSlot current = slot;
    // 同一卷可能有几本（纯文本版 + 有声版），任一本读完就算读完。下一卷在书架上
    // 分成了上下册时，它的任一分册都算这一卷在架。
    final List<_Member<T>> owned = <_Member<T>>[
      for (final _Member<T> m in members)
        if (m.slot.volume == current.volume &&
            (m.slot.split == current.split || current.split == 0))
          m,
    ];
    if (owned.isEmpty) return current;
    if (!owned.any(
      (_Member<T> m) => m.book.facts.status == ShelfReadStatus.finished,
    )) {
      return null;
    }
    final BookVolumeSlot last = owned
        .map((_Member<T> m) => m.slot)
        .reduce(
          (BookVolumeSlot a, BookVolumeSlot b) => _compare(a, b) >= 0 ? a : b,
        );
    slot = _next(last, hasMiddle: hasMiddle);
  }
  return null;
}

BookVolumeSlot? _next(BookVolumeSlot slot, {required bool hasMiddle}) {
  final num? volume = slot.volume;
  return switch (slot.split) {
    1 => (volume: volume, split: hasMiddle ? 2 : 3),
    2 => (volume: volume, split: 3),
    _ when volume == null => null,
    _ => (volume: volume.floor() + 1, split: 0),
  };
}
