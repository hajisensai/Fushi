/// 有声书全书 cue 的共享仓：每个库一个，按「书 + 版本」存着最近用到的几本。
///
/// 开一本有声书，会话启动器、阅读器、停播换编码都要同一份全书 cue（长书上万
/// 条，读一遍几十毫秒）；会话还要盯着「这本书的字幕被换了没有」。从前各读各的，盯的又是
/// 整张 `audio_cues` 表，导入 / 互联写别的书也让在播书整本重读。
///
/// 这里不靠写入方通知自己失效：每次取用先问一次这组 cue 的版本
/// （[FushiDatabase.audioCueVersion]，只走索引），版本没变才给存着的那份。所以任何连接、
/// 任何写入路径换过字幕都不会拿到旧的，表级通知只用来决定**何时再问一次**。
///
/// 成批扫很多本书的（收藏夹 / 合集的句子回放、批量制卡）与要就地改 cue 的（重新匹配、
/// 导出）不走这里，直接用仓库读：前者会把在播的那本挤出去，后者拿到的不能是共享对象。
library;

import 'dart:async';

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:meta/meta.dart';

import '../parsers/srt_parser.dart';
import 'audiobook_model.dart';
import 'audiobook_repository.dart';
import 'srt_book_repository.dart';

/// 要哪本书的 cue：正文书按 bookKey 取全部，字幕书按 uid（独立的取扁平章节、配对的归
/// 到它那本正文书，见 [SrtBookRepository.stateKeyOf]）。
@immutable
final class AudiobookCueOwner {
  /// EPUB / 漫画有声书，[key] 是正文 bookKey。
  const AudiobookCueOwner.book(this.key) : isSrtBook = false;

  /// 字幕书，[key] 是 `srt_books.uid`。
  const AudiobookCueOwner.srtBook(this.key) : isSrtBook = true;

  final String key;
  final bool isSrtBook;
}

/// `audio_cues` 里的一组 cue；[chapterHref] 为 null = 整本。
typedef _CueScope = ({String bookKey, String? chapterHref});

typedef _CueVersion = ({int count, int maxId});

/// 见库文档。
final class AudiobookCueStore {
  AudiobookCueStore._(this._db);

  /// [db] 的那一个仓。
  factory AudiobookCueStore.of(FushiDatabase db) =>
      _instances[db] ??= AudiobookCueStore._(db);

  static final Expando<AudiobookCueStore> _instances =
      Expando<AudiobookCueStore>('AudiobookCueStore');

  /// 最多存几本：在播的一本 + 阅读器里打开的另一本。
  static const int maxBooks = 2;

  final FushiDatabase _db;

  /// 按最近使用排（末尾最新）。
  final Map<_CueScope, ({_CueVersion version, List<AudioCue> cues})> _held =
      <_CueScope, ({_CueVersion version, List<AudioCue> cues})>{};

  /// 取用排成一队：同一本书的并发取用只读一次库。
  Future<void> _tail = Future<void>.value();

  /// [owner] 此刻库里的全书 cue。版本没变时各取用方拿到的是同一个列表对象；列表不可改，
  /// 里面的 cue 也是共享的，不得就地改。不要在写 cue 的事务里调（那里要的是未提交的行）。
  Future<List<AudioCue>> cuesOf(AudiobookCueOwner owner) =>
      _queued(() async => (await _read(await _scopeOf(owner))).cues);

  /// 先发一次当前的全书 cue，之后这本书自己的 cue 每换一次发一份新的。别的书的写入只多
  /// 问一次版本，不重读、不发。读库失败作为错误事件送达，下一次写入再试。
  Stream<List<AudioCue>> watch(AudiobookCueOwner owner) {
    late final StreamController<List<AudioCue>> out;
    StreamSubscription<Set<TableUpdate>>? updates;
    ({_CueScope scope, _CueVersion version})? seen;
    bool dirty = false;
    bool running = false;

    Future<void> check() async {
      dirty = true;
      if (running) return;
      running = true;
      while (dirty && !out.isClosed) {
        dirty = false;
        try {
          final List<AudioCue>? changed = await _queued(() async {
            final _CueScope scope = await _scopeOf(owner);
            final _CueVersion version = await _versionOf(scope);
            if (seen == (scope: scope, version: version)) return null;
            final ({_CueVersion version, List<AudioCue> cues}) read =
                await _read(scope, version: version);
            seen = (scope: scope, version: read.version);
            return read.cues;
          });
          if (changed != null && !out.isClosed) out.add(changed);
        } on Object catch (error, stack) {
          // 只报这一次：失败期间到达的写入（[dirty]）照样在下一圈再问。
          if (!out.isClosed) out.addError(error, stack);
        }
      }
      running = false;
    }

    // 手动 controller（不用 async*）：订阅取消必须能收敛（BUG-834）。
    out = StreamController<List<AudioCue>>(
      onListen: () {
        updates = _db
            .tableUpdates(TableUpdateQuery.onTable(_db.audioCues))
            .listen((_) => unawaited(check()));
        unawaited(check());
      },
      onCancel: () async {
        await updates?.cancel();
        unawaited(out.close());
      },
    );
    return out.stream;
  }

  Future<T> _queued<T>(Future<T> Function() body) {
    final Future<T> result = _tail.then((_) => body());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<_CueScope> _scopeOf(AudiobookCueOwner owner) async {
    if (!owner.isSrtBook) return (bookKey: owner.key, chapterHref: null);
    final String key = await SrtBookRepository(_db).stateKeyOf(owner.key);
    return (
      bookKey: key,
      chapterHref: key == owner.key ? SrtParser.defaultChapter : null,
    );
  }

  Future<_CueVersion> _versionOf(_CueScope scope) =>
      _db.audioCueVersion(scope.bookKey, chapterHref: scope.chapterHref);

  /// [version] 是调用方刚问到的版本（没有就在这里问）。
  Future<({_CueVersion version, List<AudioCue> cues})> _read(
    _CueScope scope, {
    _CueVersion? version,
  }) async {
    final ({_CueVersion version, List<AudioCue> cues})? held = _held.remove(
      scope,
    );
    if (held != null && held.version == (version ?? await _versionOf(scope))) {
      _held[scope] = held;
      return held;
    }
    final AudiobookRepository repo = AudiobookRepository(_db);
    final List<AudioCue> cues = switch (scope.chapterHref) {
      final String href => await repo.cuesForChapter(
        bookKey: scope.bookKey,
        chapterHref: href,
      ),
      null => await repo.cuesForBook(scope.bookKey),
    };
    // 版本从读到的行自己算：先问版本再读行，中间可能又换过一次。
    int maxId = 0;
    for (final AudioCue cue in cues) {
      if (cue.id! > maxId) maxId = cue.id!;
    }
    final ({_CueVersion version, List<AudioCue> cues}) read = (
      version: (count: cues.length, maxId: maxId),
      cues: List<AudioCue>.unmodifiable(cues),
    );
    _held[scope] = read;
    while (_held.length > maxBooks) {
      _held.remove(_held.keys.first);
    }
    return read;
  }
}
