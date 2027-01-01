/// 书架条目与它所属媒体服务器条目之间的进度双向同步。
///
/// ## 为什么只看数据库
///
/// 「还没推上去」不另记队列：归属行里存着上次两边一致时本机位置的戳
/// （[MediaServerBookLink.syncedLocalAt]）与服务器那条记录的样子
/// （[MediaServerBookLink.syncedServerMark]），本机的戳与它不同就是待推。断网、退出、崩溃
/// 都不会丢——下一次 [MediaServerBookProgressSync.reconcile] 照样算得出来；补传发的是那时的
/// 最新位置，不会把排队中的旧位置逐条重放。
///
/// ## 判定
///
/// 只有一侧动过取那一侧；两侧都动过（含从没对过）取较新的，经 [resolvePositionLww]，这里不
/// 另写比较。本机写入是比较后写入：判定之后本机又读了几页，这次判定作废，下一轮再判。
/// 服务器没有「带前置条件的写」，所以写之前在条目锁里现读一次；读与写之间别的设备恰好也
/// 写了，仍会被盖掉——这是服务器接口的上限。
///
/// 服务器的时刻由网页端在**打开**书时写，翻页不刷新，因此两侧都动过时它偏早：同时在网页端
/// 和本机读同一本，冲突多半判给本机。
library;

import 'dart:async';
import 'dart:math' show max;

import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/audiobook_position_layout.dart';
import 'package:fushi_engine/sync/position_lww.dart';

import 'package:fushi/src/sync/media_server_books/media_server_book_link.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_position.dart';
import 'package:fushi/src/sync/sync_resource_locks.dart';

/// 一个已登录账号的书类进度接口。实现里的网络失败照常抛，由
/// [MediaServerBookProgressSync] 收口。
abstract interface class MediaServerBookGateway {
  /// 一批条目此刻的状态；服务器上没有的条目不在结果里。
  Future<Map<String, MediaServerBookState>> readStates(List<String> itemIds);

  /// 写一条，返回写后的状态。服务器没有写进度的接口时抛
  /// [MediaServerProgressWriteUnsupported]。
  Future<MediaServerBookState> write(MediaServerBookWrite write);

  /// 有声书条目（单个音频，或「整个文件夹当一本」的文件夹）的音轨表，按本机播放顺序。
  Future<List<RemoteAudioTrack>> audioTracks(String itemId);
}

/// 服务器太旧，没有写进度的接口（Jellyfin 10.8 及更早）：只能拉，不能推。
final class MediaServerProgressWriteUnsupported implements Exception {
  const MediaServerProgressWriteUnsupported();

  @override
  String toString() => 'the media server cannot store book progress';
}

/// 一轮对账的结果。
final class MediaServerBookSyncReport {
  /// 采用了服务器位置的条目数。
  int adopted = 0;

  /// 推上去的条目数。
  int pushed = 0;

  /// 还有没推上去的本机位置（断网、服务器出错、正在播放）：要再来一轮。
  bool pending = false;
}

/// 见库文档。
final class MediaServerBookProgressSync {
  MediaServerBookProgressSync({
    required FushiDatabase db,
    required MediaServerBookGateway? Function(MediaServerBookLink link)
    gatewayFor,
    required bool Function(String progressKey) isPlaying,
    required void Function(Object error, StackTrace stack) onError,
    int Function()? nowMs,
  }) : _db = db,
       _gatewayFor = gatewayFor,
       _isPlaying = isPlaying,
       _onError = onError,
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final FushiDatabase _db;

  /// 归属 → 那个账号的接口；账号已登出时为 null（归属休眠）。
  final MediaServerBookGateway? Function(MediaServerBookLink link) _gatewayFor;

  /// 这本有声书正在播：播放器拿着自己的位置，落进库里的服务器位置会被它下一次存档盖掉，
  /// 所以播放中只推不拉。阅读器不需要这道门——它听 [ReaderProgressStore.landings]。
  final bool Function(String progressKey) _isPlaying;
  final void Function(Object error, StackTrace stack) _onError;
  final int Function() _nowMs;

  MediaServerBookLinkRepository get _links =>
      MediaServerBookLinkRepository(_db);

  /// 服务器太旧、不收进度的账号（本次运行内不再试）。
  final Set<String> _readOnlyAccounts = <String>{};

  /// 推不上去、而且等多久都推不上去的本机位置（服务器没有这个条目、结构换算不了、服务器
  /// 不收）：归属键 → 当时的戳。同一个位置不再被 [dirtyKeys] 反复报出来；整轮对账照旧看它。
  final Map<String, int> _unpushable = <String, int>{};

  /// 本机位置还没推上去的归属（[MediaServerBookLink.key]）：只比戳，不读书、不联网。
  Future<Set<String>> dirtyKeys() async {
    final List<MediaServerBookLink> links = <MediaServerBookLink>[
      for (final MediaServerBookLink link in await _links.all())
        if (_gatewayFor(link) != null) link,
    ];
    final Map<String, int> stamps = await _localStamps(links);
    return <String>{
      for (final MediaServerBookLink link in links)
        if (_localMoved(link, stamps[link.key]) &&
            stamps[link.key] != _unpushable[link.key])
          link.key,
    };
  }

  /// 各归属本机位置的戳；没有位置的不在结果里。
  Future<Map<String, int>> _localStamps(List<MediaServerBookLink> links) async {
    final List<MediaServerBookLink> books = <MediaServerBookLink>[
      for (final MediaServerBookLink link in links)
        if (link.host == MediaServerLinkHost.book) link,
    ];
    final List<MediaServerBookLink> audio = <MediaServerBookLink>[
      for (final MediaServerBookLink link in links)
        if (link.host == MediaServerLinkHost.audiobook) link,
    ];
    final Map<String, BookPosition> read = await _db.getBookPositionsFor(
      <String>[for (final MediaServerBookLink link in books) link.hostUid],
    );
    final Map<String, String> progressKeys = await _db.srtBookProgressKeysOf(
      <String>[for (final MediaServerBookLink link in audio) link.hostUid],
    );
    final Map<String, AudiobookPosition> heard = audio.isEmpty
        ? const <String, AudiobookPosition>{}
        : await AudiobookStateStore(_db).allPositions();
    return <String, int>{
      for (final MediaServerBookLink link in books)
        if (read[link.hostUid] case final BookPosition position)
          link.key: position.updatedAt,
      for (final MediaServerBookLink link in audio)
        if (heard[progressKeys[link.hostUid]] case final AudiobookPosition at
            when _hasAudioPosition(at))
          link.key: at.updatedAtMs,
    };
  }

  static bool _hasAudioPosition(AudiobookPosition at) =>
      at.updatedAtMs != 0 || at.positionMs != 0;

  /// 对账：[onlyKeys] 为 null = 全部归属，否则只对 [MediaServerBookLink.key] 在其中的。
  /// 单本失败只记日志，不影响别的书。
  Future<MediaServerBookSyncReport> reconcile({Set<String>? onlyKeys}) async {
    final MediaServerBookSyncReport report = MediaServerBookSyncReport();
    final Map<String, List<MediaServerBookLink>> byAccount =
        <String, List<MediaServerBookLink>>{};
    for (final MediaServerBookLink link in await _links.all()) {
      if (onlyKeys != null && !onlyKeys.contains(link.key)) continue;
      (byAccount['${link.provider}:${link.accountId}'] ??=
              <MediaServerBookLink>[])
          .add(link);
    }
    for (final MapEntry<String, List<MediaServerBookLink>> account
        in byAccount.entries) {
      final MediaServerBookGateway? gateway = _gatewayFor(account.value.first);
      if (gateway == null) continue;
      try {
        await _reconcileAccount(account.key, gateway, account.value, report);
      } on Exception catch (e, stack) {
        // 连不上 / 服务器报错：这个账号整体留到下一轮。
        report.pending = true;
        _onError(e, stack);
      }
    }
    return report;
  }

  Future<void> _reconcileAccount(
    String account,
    MediaServerBookGateway gateway,
    List<MediaServerBookLink> links,
    MediaServerBookSyncReport report,
  ) async {
    final List<MediaServerBookLink> ready = <MediaServerBookLink>[];
    final List<MediaServerBookLink> unreachable = <MediaServerBookLink>[];
    for (final MediaServerBookLink link in links) {
      if (link.unit != MediaServerPositionUnit.audio ||
          link.tracks.isNotEmpty) {
        ready.add(link);
        continue;
      }
      final List<RemoteAudioTrack> tracks = await gateway.audioTracks(
        link.itemId,
      );
      if (tracks.isEmpty) {
        unreachable.add(link);
        continue;
      }
      final MediaServerBookLink known = link.withTracks(tracks);
      await _links.saveTracks(known);
      ready.add(known);
    }
    final Map<String, MediaServerBookState> states = await gateway.readStates(
      <String>[for (final MediaServerBookLink link in ready) ..._itemIds(link)],
    );
    final Map<String, int> stamps = await _localStamps(links);
    for (final MediaServerBookLink link in ready) {
      // 服务器上没有这个条目了（删了、挪了、没权限）：归属留着，条目回来就接着同步。
      if (!_itemIds(link).every(states.containsKey)) {
        unreachable.add(link);
        continue;
      }
      // 先按整批读到的状态筛：绝大多数条目两边都没动，不值得每本再拿锁、再请求一次。
      if (!_localMoved(link, stamps[link.key]) &&
          !_remoteMoved(
            link,
            serverPositionOf(link, states, nowMs: _nowMs()),
          )) {
        continue;
      }
      try {
        if (!await _syncOne(account, gateway, link, report)) {
          unreachable.add(link);
        }
      } on Exception catch (e, stack) {
        report.pending = true;
        _onError(e, stack);
      }
    }
    for (final MediaServerBookLink link in unreachable) {
      if (stamps[link.key] case final int stamp) _unpushable[link.key] = stamp;
    }
  }

  static List<String> _itemIds(MediaServerBookLink link) =>
      link.unit == MediaServerPositionUnit.audio
      ? <String>[for (final RemoteAudioTrack t in link.tracks) t.ino]
      : <String>[link.itemId];

  static bool _localMoved(MediaServerBookLink link, int? stamp) =>
      stamp != null && stamp != link.syncedLocalAt;

  static bool _remoteMoved(
    MediaServerBookLink link,
    MediaServerRemotePosition? remote,
  ) => remote != null && remote.state.mark != link.syncedServerMark;

  /// 返回 false = 这本书的结构与服务器的记法换算不了。
  Future<bool> _syncOne(
    String account,
    MediaServerBookGateway gateway,
    MediaServerBookLink stale,
    MediaServerBookSyncReport report,
  ) async {
    final _LocalSide? side = await _localSide(stale);
    if (side == null) return false;
    await syncResourceLocks.withResources(<String>{
      side.lock,
    }, () => _syncOneLocked(account, gateway, stale, report));
    return true;
  }

  /// 一本书的完整一步，在条目锁里跑：两侧都现读，按库文档的规则判定、写一侧、记基线。
  Future<void> _syncOneLocked(
    String account,
    MediaServerBookGateway gateway,
    MediaServerBookLink stale,
    MediaServerBookSyncReport report,
  ) async {
    final MediaServerBookLink? link = await _links.get(
      stale.host,
      stale.hostUid,
    );
    // 等锁期间换了归属：按新归属的下一轮走，别拿旧账号的接口去写它。
    if (link == null ||
        link.accountId != stale.accountId ||
        link.itemId != stale.itemId) {
      return;
    }
    final _LocalSide? side = await _localSide(link);
    if (side == null) return;
    final Map<String, MediaServerBookState> states = await gateway.readStates(
      _itemIds(link),
    );
    if (!_itemIds(link).every(states.containsKey)) return;
    final int now = _nowMs();
    final MediaServerRemotePosition? remote = serverPositionOf(
      link,
      states,
      nowMs: now,
    );
    final bool remoteMoved = _remoteMoved(link, remote);
    final bool localMoved = _localMoved(
      link,
      side.position == null ? null : side.stamp,
    );
    if (!localMoved && !remoteMoved) return;

    final MediaServerPosition? local = side.position;
    if (remote != null && local != null && _samePlace(link, local, remote)) {
      await _links.markSynced(
        link,
        localAt: side.stamp,
        serverMark: remote.state.mark,
      );
      return;
    }
    final bool adopt =
        remote != null &&
        remoteMoved &&
        (local == null ||
            !localMoved ||
            _remoteWins(local, side.stamp, remote, now));
    if (adopt) {
      if (link.host == MediaServerLinkHost.audiobook &&
          _isPlaying(side.progressKey)) {
        report.pending = true;
        return;
      }
      final int? landedAt = await side.adopt(remote);
      if (landedAt == null) {
        report.pending = true;
        return;
      }
      await _links.markSynced(
        link,
        localAt: landedAt,
        serverMark: remote.state.mark,
      );
      report.adopted++;
      return;
    }
    if (local == null) return;
    if (_readOnlyAccounts.contains(account)) {
      _unpushable[link.key] = side.stamp;
      return;
    }
    await _push(account, gateway, link, side, local, states, remote, report);
  }

  Future<void> _push(
    String account,
    MediaServerBookGateway gateway,
    MediaServerBookLink link,
    _LocalSide side,
    MediaServerPosition local,
    Map<String, MediaServerBookState> states,
    MediaServerRemotePosition? remote,
    MediaServerBookSyncReport report,
  ) async {
    // 时刻必须晚于服务器现有的那条：分成多个条目的有声书靠它认「最近在听哪一条」，别的
    // 设备也靠它判新旧。
    final int playedAt = _stampAfter(
      remote?.state.playedAtMs ?? 0,
      side.stamp,
      _nowMs(),
    );
    MediaServerBookState? written;
    try {
      for (final MediaServerBookWrite write in serverWritesFor(
        link,
        local,
        states,
        playedAtMs: playedAt,
      )) {
        final MediaServerBookState state = await gateway.write(write);
        written ??= state;
      }
    } on MediaServerProgressWriteUnsupported catch (e, stack) {
      _readOnlyAccounts.add(account);
      _unpushable[link.key] = side.stamp;
      _onError(e, stack);
      return;
    }
    await _links.markSynced(
      link,
      localAt: side.stamp,
      serverMark: written!.mark,
    );
    report.pushed++;
  }

  /// 落笔的时刻：动作发生的 [at]，且晚于被它替换的 [previous]。两者都按 [now] 判毒戳（不按
  /// [at] 判：很久以前读的一页要压过昨天的服务器记录时，昨天不是「未来」）。
  static int _stampAfter(int previous, int at, int now) => capFutureSyncStamp(
    max(
      trustedStoredSyncStamp(at, nowMs: now),
      trustedStoredSyncStamp(previous, nowMs: now) + 1,
    ),
    nowMs: now,
  );

  bool _remoteWins(
    MediaServerPosition local,
    int localStamp,
    MediaServerRemotePosition remote,
    int now,
  ) {
    final ({int positionMs, int updatedAtMs}) winner = resolvePositionLww(
      localPositionMs: local.value,
      localUpdatedAtMs: localStamp,
      remotePositionMs: remote.position.value,
      remoteUpdatedAtMs: remote.state.playedAtMs,
      nowMs: now,
    );
    return winner.positionMs == remote.position.value;
  }

  /// 两侧停在同一处：页到页、音频到秒、比例到万分之一。本机到了末尾而服务器还没标已读，
  /// 不算同一处（那一条要推上去）。
  static bool _samePlace(
    MediaServerBookLink link,
    MediaServerPosition local,
    MediaServerRemotePosition remote,
  ) {
    if (local.atEnd && !remote.state.played) return false;
    if (local.atEnd && remote.position.atEnd) return true;
    final int tolerance = switch (link.unit) {
      MediaServerPositionUnit.page => 0,
      MediaServerPositionUnit.audio => 1000,
      MediaServerPositionUnit.fraction => kMediaServerFractionScale ~/ 10000,
    };
    return (local.value - remote.position.value).abs() <= tolerance;
  }

  Future<_LocalSide?> _localSide(MediaServerBookLink link) =>
      switch (link.host) {
        MediaServerLinkHost.book => _bookSide(link),
        MediaServerLinkHost.audiobook => _audioSide(link),
      };

  /// 结构换算不了（没有页数 / 章节）时为 null。
  Future<_LocalSide?> _bookSide(MediaServerBookLink link) async {
    final EpubBookRow? row = await _db.getEpubBookByUid(link.hostUid);
    if (row == null || !row.progressShape.hasBookLevel) return null;
    final EpubBookShelfRow? book = (await _db.getEpubBookShelfRows(
      bookKey: row.bookKey,
    )).firstOrNull;
    if (book == null) return null;
    final bool paged = BookFormat.parseOrEpub(book.format).isPagedImageBook;
    final MediaServerBookShape shape = MediaServerBookShape(
      paged: paged,
      sectionCount: book.chapterCount,
      sectionChars: paged ? const <int>[] : book.sectionChars,
    );
    if (!shape.convertible(link.unit)) return null;
    final BookPosition? position = await _db.getBookPosition(book.uid);
    return _LocalSide(
      lock: syncBookResource(book.bookKey),
      progressKey: book.bookKey,
      stamp: position?.updatedAt ?? 0,
      position: position == null
          ? null
          : bookPositionToServer(position, shape, link.unit),
      adopt: (MediaServerRemotePosition remote) async {
        final ({int sectionIndex, int normCharOffset})? target =
            serverPositionToBook(remote.position, shape, link.unit);
        if (target == null) return null;
        final ReaderProgressOutcome outcome = await ReaderProgressStore(_db)
            .commit(
              AdoptedProgressWrite(
                bookUid: book.uid,
                sectionIndex: target.sectionIndex,
                normCharOffset: target.normCharOffset,
                // 页式书的位置行恒带精确锚（缺席 = 「重置阅读状态」写回的开头）。
                charAnchor: paged
                    ? const ReaderCharAnchor.exact(0)
                    : ReaderCharAnchor.none,
                sourceStamp: remote.state.playedAtMs,
                guard: DecidedAgainst(position?.updatedAt ?? 0),
                raiseAboveLocal: true,
              ),
            );
        return outcome is ReaderProgressWritten
            ? outcome.position.updatedAt
            : null;
      },
    );
  }

  Future<_LocalSide?> _audioSide(MediaServerBookLink link) async {
    if (link.tracks.isEmpty) return null;
    final SrtBookRepository books = SrtBookRepository(_db);
    final SrtBook? book = await books.findByUid(link.hostUid);
    if (book == null) return null;
    // 文件数对不上（用户在本机换过音频）：同一个毫秒数在两边不是同一处，不同步。
    final int files = book.audioPaths?.length ?? 0;
    if (files != 0 && files != link.tracks.length) return null;
    final String progressKey = await books.stateKeyOf(book.uid);
    final List<int> durations = audiobookPositionDurationsOf(
      await audiobookStoredFileDurations(_db, progressKey),
      remoteTrackDurationsMs: <int>[
        for (final RemoteAudioTrack t in link.tracks) t.durationMs,
      ],
    );
    final AudiobookStateStore store = AudiobookStateStore(_db);
    final AudiobookPosition position = await store.position(progressKey);
    return _LocalSide(
      lock: 'media-server-audio:$progressKey',
      progressKey: progressKey,
      stamp: position.updatedAtMs,
      position: !_hasAudioPosition(position)
          ? null
          : audiobookPositionToServer(
              position.positionMs,
              durations,
              link.tracks,
            ),
      adopt: (MediaServerRemotePosition remote) async {
        final int stamp = _stampAfter(
          position.updatedAtMs,
          remote.state.playedAtMs,
          _nowMs(),
        );
        final bool landed = await store.compareAndSetPosition(
          progressKey,
          expectedStampMs: position.updatedAtMs,
          positionMs: serverPositionToAudiobook(
            remote.position,
            durations,
            link.tracks,
          ),
          stampMs: stamp,
        );
        return landed ? stamp : null;
      },
    );
  }
}

/// 一条归属的本机一侧：此刻的位置（服务器单位；没读过 / 换算不了为 null）、它的戳、把
/// 服务器位置落进本机的写口（比较后写入，返回落地的戳；本机已被改写返回 null）。
final class _LocalSide {
  const _LocalSide({
    required this.lock,
    required this.progressKey,
    required this.stamp,
    required this.position,
    required this.adopt,
  });

  final String lock;
  final String progressKey;
  final int stamp;
  final MediaServerPosition? position;
  final Future<int?> Function(MediaServerRemotePosition remote) adopt;
}
