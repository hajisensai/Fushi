/// TXT 书换了分章写法之后，朗读选角这一侧按章记的东西：逐句指定（章 + 句首可匹配偏移）、
/// 每章的叙述者 / 主角 / 标过没有、头像从哪一章起用。
///
/// 这些不在库里，是每本书、每个系列各一个 JSON 文件（[TtsCastStore] / [SeriesCastStore]），
/// 库事务管不到：[remapCastsAfterTextSplit] 写完返回 [CastSplitRemap]，事务没提交成时由
/// 调用方 [CastSplitRemap.undo]。
library;

import 'dart:io';

import 'package:fushi_engine/tts/cast/cast_avatar.dart';
import 'package:fushi_engine/tts/cast/cast_first_person.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';

/// 两种切法之间的换算，可匹配字符口径（逐句指定用的口径）。
abstract interface class CastSectionRemapper {
  /// 旧章 [section] 的第 [offset] 个字落到哪；没有这一章返回 null。
  ({int section, int offset})? castPositionOf(int section, int offset);

  /// 与新章 [section] 有共同正文的旧章，按先后；新章没有正文时为空。
  List<int> castSourcesOf(int section);

  /// 新章数。
  int get castSectionCount;
}

/// 已经写下的迁移，可撤。
final class CastSplitRemap {
  CastSplitRemap._(this._castStore, this._bookKey, this._castFileBefore);

  final TtsCastStore _castStore;
  final String _bookKey;
  final TtsCast? _castFileBefore;
  final List<Future<void> Function()> _undoSeries = <Future<void> Function()>[];

  Future<void> undo() async {
    if (_castFileBefore case final TtsCast before) {
      await _castStore.save(_bookKey, before);
    }
    for (final Future<void> Function() undo in _undoSeries) {
      await undo();
    }
  }
}

/// 迁 [root]（`EngineStorageArea.ttsCast`）里 [bookKey] 的选角表与各系列档案里从这本书
/// 起用的头像。中途失败先撤掉已经写下的再抛。
Future<CastSplitRemap> remapCastsAfterTextSplit({
  required Directory root,
  required String bookKey,
  required CastSectionRemapper remapper,
}) async {
  final TtsCastStore casts = TtsCastStore(root);
  final SeriesCastStore series = SeriesCastStore(root);
  TtsCast? before;
  if (await casts.exists(bookKey)) {
    await casts.update(bookKey, (TtsCast cast) {
      before = TtsCast.fromJson(cast.toJson());
      _remapCast(cast, bookKey, remapper);
    });
  }
  final CastSplitRemap done = CastSplitRemap._(casts, bookKey, before);
  try {
    for (final String key in await series.keysWithAvatarsFrom(bookKey)) {
      late CastAvatars old;
      await series.update(key, (SeriesCastProfile profile) {
        old = <String, List<CastAvatar>>{
          for (final MapEntry<String, List<CastAvatar>> e
              in profile.voices.avatars.entries)
            e.key: List<CastAvatar>.of(e.value),
        };
        _remapAvatars(profile.voices.avatars, bookKey, remapper);
      });
      done._undoSeries.add(
        () => series.update(key, (SeriesCastProfile profile) {
          profile.voices.avatars
            ..clear()
            ..addAll(old);
        }),
      );
    }
  } catch (_) {
    await done.undo();
    rethrow;
  }
  return done;
}

void _remapCast(TtsCast cast, String bookKey, CastSectionRemapper remapper) {
  final Map<String, TtsCastLine> lines = <String, TtsCastLine>{};
  cast.lines.forEach((String key, TtsCastLine line) {
    final ({int section, int matchStart})? at = ttsLinePosition(key);
    final ({int section, int offset})? to = at == null
        ? null
        : remapper.castPositionOf(at.section, at.matchStart);
    lines[to == null ? key : ttsLineKey(to.section, to.offset)] = line;
  });
  cast.lines
    ..clear()
    ..addAll(lines);

  // 按章记的：新章取与它有共同正文的各旧章的并集。一章拆成几章，每章都带着原来的；几章并成
  // 一章，各章的都留着。标过没有则要每一章都标过才算，否则没标的那段不会再标。
  final List<List<int>> sources = <List<int>>[
    for (int s = 0; s < remapper.castSectionCount; s++)
      remapper.castSourcesOf(s),
  ];
  final Map<int, List<TtsCastPov>> pov = <int, List<TtsCastPov>>{};
  final Map<int, List<String>> leads = <int, List<String>>{};
  for (final (int section, List<int> from) in sources.indexed) {
    for (final int old in from) {
      for (final TtsCastPov p in cast.narratorsOf(old)) {
        final List<TtsCastPov> list = pov[section] ??= <TtsCastPov>[];
        final int at = list.indexWhere((TtsCastPov o) => o.name == p.name);
        if (at < 0) {
          list.add(p);
        } else {
          list[at] = TtsCastPov(
            name: p.name,
            words: <String>{...list[at].words, ...p.words}.toList(),
          );
        }
      }
      for (final String name in cast.leads[old] ?? const <String>[]) {
        final List<String> list = leads[section] ??= <String>[];
        if (!list.contains(name)) list.add(name);
      }
    }
  }
  cast.pov
    ..clear()
    ..addAll(pov);
  cast.leads
    ..clear()
    ..addAll(leads);
  cast.annotatedSections = <int>{
    for (final (int section, List<int> from) in sources.indexed)
      if (from.isNotEmpty && from.every(cast.annotatedSections.contains))
        section,
  };
  _remapAvatars(cast.avatars, bookKey, remapper);
}

/// 起用的那一章换成它开头那个字现在所在的章。
void _remapAvatars(
  CastAvatars avatars,
  String bookKey,
  CastSectionRemapper remapper,
) {
  for (final List<CastAvatar> list in avatars.values) {
    for (int i = 0; i < list.length; i++) {
      final CastAvatar avatar = list[i];
      if (avatar.isPending || avatar.book != bookKey) continue;
      final ({int section, int offset})? to = remapper.castPositionOf(
        avatar.section,
        0,
      );
      if (to == null) continue;
      list[i] = CastAvatar(
        file: avatar.file,
        book: avatar.book,
        section: to.section,
      );
    }
  }
}
