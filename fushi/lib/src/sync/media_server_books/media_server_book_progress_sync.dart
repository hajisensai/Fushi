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
/// 另写比较。例外与边界：
///
/// - 从没对过、本机停在开头（有声书：这次从开头起播）：取更远的一侧。「打开看了一眼」不是
///   比服务器更新的阅读，而断网从头听了很久的也不能被服务器上更靠前的旧位置盖掉。
/// - 服务器只标了读完、没有位置（手动「标为已播放」）：只给本机补上读完标记，位置不动；标记
///   比本机最后一次阅读新，就当两边已一致，不再把旧位置推上去。
/// - 本机的戳比上次对齐时还旧（或位置没了）：库被旧备份换掉了，基线作废，按两侧都动过判。
/// - 有声书起播时没等到服务器答复（[MediaServerBookProgressSync.noteOpening]）：之后按起播
///   那一刻的本机位置判，不让起播后自动存的旧位置因为戳新就赢。
///
/// 本机写入是比较后写入：判定之后本机又读了几页，这次判定作废，下一轮再判。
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

import 'package:fushi/src/sync/external_progress_adoption.dart';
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
  /// 空表 = 服务器还没扫描完；null = 条目不在了。
  Future<List<RemoteAudioTrack>?> audioTracks(String itemId);
}

/// 服务器不认这个账号的登录凭据了（401：令牌被吊销、改了密码）。重试没有用，要重新登录。
final class MediaServerSignInRejected implements Exception {
  const MediaServerSignInRejected(this.cause);

  final Object cause;

  @override
  String toString() => 'the media server rejected the sign-in: $cause';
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

  /// 这一轮里服务器开始拒绝登录凭据的账号 id（每个登录会话只报一次）。
  final List<String> signInRejected = <String>[];

  /// 这一轮才发现服务器上找不到的书的书名（每本只报一次）。
  final List<String> goneTitles = <String>[];
}

/// 见库文档。
final class MediaServerBookProgressSync {
  MediaServerBookProgressSync({
    required FushiDatabase db,
    required MediaServerBookGateway? Function(MediaServerBookLink link)
    gatewayFor,
    required bool Function(String progressKey) isPlaying,
    required Future<bool> Function(String progressKey, int positionMs)
    seekPlaying,
    required void Function(Object error, StackTrace stack) onError,
    int Function()? nowMs,
  }) : _db = db,
       _gatewayFor = gatewayFor,
       _isPlaying = isPlaying,
       _seekPlaying = seekPlaying,
       _onError = onError,
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final FushiDatabase _db;

  /// 归属 → 那个账号的接口；账号已登出时为 null（归属休眠）。
  final MediaServerBookGateway? Function(MediaServerBookLink link) _gatewayFor;

  /// 这本有声书正在播：播放器拿着自己的位置，落进库里的服务器位置会被它下一次存档盖掉，
  /// 所以播放中只推不拉；唯一的例外是起播时没等到、随后才到的那一次（[_seekPlaying]）。阅读器不需要这道门——它听 [ReaderProgressStore.landings]。
  final bool Function(String progressKey) _isPlaying;

  /// 让正在播的这本有声书跳到全书毫秒；没在播（或还在装载）返回 false。
  final Future<bool> Function(String progressKey, int positionMs) _seekPlaying;
  final void Function(Object error, StackTrace stack) _onError;
  final int Function() _nowMs;

  MediaServerBookLinkRepository get _links =>
      MediaServerBookLinkRepository(_db);

  /// 服务器太旧、不收进度的账号（本次运行内不再试）。
  final Set<String> _readOnlyAccounts = <String>{};

  /// 登录凭据被拒的账号 → 当时那个接口实例。重新登录后接口实例会换，拒绝随之作废；在那之前
  /// 这个账号休眠，与登出同样对待，不再逐轮重试。
  final Map<String, MediaServerBookGateway> _rejected =
      <String, MediaServerBookGateway>{};

  /// 推不上去、而且等多久都推不上去的本机位置（服务器没有这个条目、结构换算不了、服务器
  /// 不收）：归属键 → 当时的戳。同一个位置不再被 [dirtyKeys] 反复报出来；整轮对账照旧看它。
  final Map<String, int> _unpushable = <String, int>{};

  /// 起播时还没有答复的有声书：归属键 → 那一刻的本机位置（戳 0 = 没听过）。判完就清。
  final Map<String, _Opening> _openings = <String, _Opening>{};

  /// 起播后本机位置离起播点这么近，都算「还是从那里接着放」，不算用户自己挪的。
  static const int _kStillOpeningMs = 60 * 1000;

  /// 不超过这里算停在开头：起播 / 装载本身就会把位置挪动一点。
  static const int _kAudioStartMs = 2 * 1000;

  /// 记下 [srtBookUid] 起播这一刻的本机位置，供晚到的答复裁决。没有归属的书不记。
  Future<void> noteOpening(String srtBookUid) async {
    final MediaServerBookLink? link = await _links.get(
      MediaServerLinkHost.audiobook,
      srtBookUid,
    );
    if (link == null) return;
    final AudiobookPosition at = await AudiobookStateStore(
      _db,
    ).position(await SrtBookRepository(_db).stateKeyOf(srtBookUid));
    _openings[link.key] = (stampMs: at.updatedAtMs, positionMs: at.positionMs);
  }

  /// 本机位置还没推上去的归属（[MediaServerBookLink.key]）：只比戳，不读书、不联网。
  Future<Set<String>> dirtyKeys() async {
    final List<MediaServerBookLink> links = <MediaServerBookLink>[
      for (final MediaServerBookLink link in await _links.all())
        if (_usableGateway(link) != null) link,
    ];
    final Map<String, int> stamps = await _localStamps(links);
    return <String>{
      for (final MediaServerBookLink link in links)
        if (stamps.containsKey(link.key) &&
            _localChange(link, stamps[link.key]) != _LocalChange.none &&
            stamps[link.key] != _unpushable[link.key])
          link.key,
    };
  }

  static String _accountOf(MediaServerBookLink link) =>
      '${link.provider}:${link.accountId}';

  /// 归属所在账号此刻能用的接口；登出了、或凭据被拒之后还没重新登录时为 null。
  MediaServerBookGateway? _usableGateway(MediaServerBookLink link) {
    final MediaServerBookGateway? gateway = _gatewayFor(link);
    return identical(gateway, _rejected[_accountOf(link)]) ? null : gateway;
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
      (byAccount[_accountOf(link)] ??= <MediaServerBookLink>[]).add(link);
    }
    for (final MapEntry<String, List<MediaServerBookLink>> account
        in byAccount.entries) {
      final MediaServerBookGateway? gateway = _usableGateway(
        account.value.first,
      );
      if (gateway == null) continue;
      try {
        await _reconcileAccount(account.key, gateway, account.value, report);
      } on MediaServerSignInRejected catch (e, stack) {
        // 并行的另一轮可能已经报过。
        if (identical(_rejected[account.key], gateway)) continue;
        _rejected[account.key] = gateway;
        report.signInRejected.add(account.value.first.accountId);
        _onError(e, stack);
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
    final List<MediaServerBookLink> gone = <MediaServerBookLink>[];
    for (final MediaServerBookLink link in links) {
      if (link.unit != MediaServerPositionUnit.audio ||
          link.tracks.isNotEmpty) {
        ready.add(link);
        continue;
      }
      final List<RemoteAudioTrack>? tracks = await gateway.audioTracks(
        link.itemId,
      );
      if (tracks == null || tracks.isEmpty) {
        (tracks == null ? gone : unreachable).add(link);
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
    for (MediaServerBookLink link in ready) {
      // 服务器上没有这个条目了（删了、改名 / 挪了位置、没权限）。文件夹里的文件改过名的还
      // 认得出来；认不出来的归属留着，条目回来就接着同步。
      if (!_itemIds(link).every(states.containsKey)) {
        final MediaServerBookLink? renamed = await _renamedTracks(
          gateway,
          link,
        );
        if (renamed == null) {
          gone.add(link);
          continue;
        }
        link = renamed;
        states.addAll(await gateway.readStates(_itemIds(link)));
      }
      // 先按整批读到的状态筛：绝大多数条目两边都没动，不值得每本再拿锁、再请求一次。
      if (!_diverged(
        link,
        stamps[link.key],
        serverRecordOf(link, states, nowMs: _nowMs()),
      )) {
        _openings.remove(link.key);
        continue;
      }
      try {
        if (!await _syncOne(account, gateway, link, report)) {
          unreachable.add(link);
        }
      } on MediaServerSignInRejected {
        rethrow;
      } on Exception catch (e, stack) {
        report.pending = true;
        _onError(e, stack);
      }
    }
    for (final MediaServerBookLink link in gone) {
      if (link.syncedServerMark == link.goneMark) continue;
      await _links.markGone(link);
      if (await _titleOf(link) case final String title) {
        report.goneTitles.add(title);
      }
    }
    for (final MediaServerBookLink link in unreachable.followedBy(gone)) {
      _openings.remove(link.key);
      if (stamps[link.key] case final int stamp) _unpushable[link.key] = stamp;
    }
  }

  /// 条目 id 由路径算出：文件夹还在、里面的文件改过名时，按顺序逐个时长相同就是原来那些
  /// 文件，把归属里的音轨表换成新的。对不上返回 null。
  Future<MediaServerBookLink?> _renamedTracks(
    MediaServerBookGateway gateway,
    MediaServerBookLink link,
  ) async {
    if (link.unit != MediaServerPositionUnit.audio) return null;
    final List<RemoteAudioTrack>? now = await gateway.audioTracks(link.itemId);
    if (now == null || now.length != link.tracks.length) return null;
    for (int i = 0; i < now.length; i++) {
      if ((now[i].durationMs - link.tracks[i].durationMs).abs() > 1000) {
        return null;
      }
    }
    final MediaServerBookLink renamed = link.withTracks(now);
    await _links.saveTracks(renamed);
    return renamed;
  }

  Future<String?> _titleOf(MediaServerBookLink link) async =>
      switch (link.host) {
        MediaServerLinkHost.book => (await _db.getEpubBookByUid(
          link.hostUid,
        ))?.title,
        MediaServerLinkHost.audiobook => (await SrtBookRepository(
          _db,
        ).findByUid(link.hostUid))?.title,
      };

  static List<String> _itemIds(MediaServerBookLink link) =>
      link.unit == MediaServerPositionUnit.audio
      ? <String>[for (final RemoteAudioTrack t in link.tracks) t.ino]
      : <String>[link.itemId];

  /// 本机相对上次对齐动没动。[stamp] 为 null = 本机没有位置。
  ///
  /// 本机的每次写入都让戳变大，所以戳比对齐时还旧、或对齐过的位置没了，只可能是库被旧备份
  /// 换掉了：基线说的是另一份数据，作废。
  static _LocalChange _localChange(MediaServerBookLink link, int? stamp) {
    final int? base = link.syncedLocalAt;
    if (stamp == base) return _LocalChange.none;
    if (base != null && (stamp == null || stamp < base)) {
      return _LocalChange.baselineVoid;
    }
    return _LocalChange.moved;
  }

  /// 两侧有没有要处理的差异（整批预筛与锁内判定共用）。
  static bool _diverged(
    MediaServerBookLink link,
    int? stamp,
    MediaServerRemoteRecord? remote,
  ) => switch (_localChange(link, stamp)) {
    _LocalChange.none => _remoteMoved(link, remote?.state),
    _LocalChange.moved => true,
    _LocalChange.baselineVoid => stamp != null || remote != null,
  };

  static bool _remoteMoved(
    MediaServerBookLink link,
    MediaServerBookState? remote,
  ) => remote != null && remote.mark != link.syncedServerMark;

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
    final MediaServerRemoteRecord? record = serverRecordOf(
      link,
      states,
      nowMs: now,
    );
    final int? stamp = side.hasPosition ? side.stamp : null;
    if (!_diverged(link, stamp, record)) {
      _openings.remove(link.key);
      return;
    }

    final MediaServerPosition? local = side.position;
    final MediaServerPosition? remotePosition = record?.position;
    final MediaServerRemotePosition? remote = remotePosition == null
        ? null
        : (position: remotePosition, state: record!.state);
    if (record != null &&
        remote == null &&
        _readMarkWins(link, side, stamp, record.state)) {
      _openings.remove(link.key);
      if (side.bookKey case final String bookKey) {
        final int at = record.state.playedAtMs;
        await _db.markEpubBookCompletedIfUnset(
          bookKey,
          DateTime.fromMillisecondsSinceEpoch(at > 0 && at < now ? at : now),
        );
      }
      await _links.markSynced(
        link,
        localAt: stamp,
        serverMark: record.state.mark,
      );
      report.adopted++;
      return;
    }
    if (remote != null && local != null && _samePlace(link, local, remote)) {
      _openings.remove(link.key);
      await _links.markSynced(
        link,
        localAt: side.stamp,
        serverMark: remote.state.mark,
      );
      return;
    }
    final _Opening? opening = _openingOf(link, side);
    if (remote != null && _adopts(link, side, opening, remote, now)) {
      if (link.host == MediaServerLinkHost.audiobook &&
          _isPlaying(side.progressKey) &&
          ((opening == null && !_openedFresh(link)) ||
              !await _seekPlaying(side.progressKey, side.audioMsOf!(remote)))) {
        report.pending = true;
        return;
      }
      _openings.remove(link.key);
      // 播放器刚跳过去时可能抢先存了一次档：那一行已经在服务器位置上，下一轮照常推。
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
    _openings.remove(link.key);
    if (local == null) return;
    if (_readOnlyAccounts.contains(account)) {
      _unpushable[link.key] = side.stamp;
      return;
    }
    await _push(
      account,
      gateway,
      link,
      side,
      local,
      states,
      record?.state,
      report,
    );
  }

  /// 服务器上「读完了」的标记要不要接下来（并就此算两边一致）：没接过、且本机之后没有再读。
  /// 本机在它之后读过是重读，位置照常推；从没对过、停在开头的只是打开看了一眼，不算重读。
  bool _readMarkWins(
    MediaServerBookLink link,
    _LocalSide side,
    int? stamp,
    MediaServerBookState remote,
  ) {
    final _LocalChange change = _localChange(link, stamp);
    if (change == _LocalChange.moved && !_remoteMoved(link, remote)) {
      return false;
    }
    if (change == _LocalChange.none || stamp == null) return true;
    final int? audioMs = side.audioMs;
    final bool atStart = audioMs == null
        ? side.position?.value == 0
        : audioMs <= _kAudioStartMs;
    return (!link.aligned && atStart) || remote.playedAtMs >= stamp;
  }

  /// 起播时没等到答复、到现在还从那里接着放的那本书的起播位置；离开起播点（自己挪的，或听了
  /// 一阵）之后就是真听过的进度，按此刻的位置判。
  _Opening? _openingOf(MediaServerBookLink link, _LocalSide side) {
    final _Opening? opening = _openings[link.key];
    final int? audioMs = side.audioMs;
    if (opening == null || audioMs == null) return null;
    final bool still = (audioMs - opening.positionMs).abs() <= _kStillOpeningMs;
    return still ? opening : null;
  }

  /// 本机这份进度是从没对过、从开头起步的：此刻就停在开头，或这次是从开头起播的有声书。
  bool _startedFresh(
    MediaServerBookLink link,
    _LocalSide side,
    MediaServerPosition local,
  ) {
    if (link.aligned) return false;
    final int? audioMs = side.audioMs;
    if (audioMs == null) return local.value == 0;
    return audioMs <= _kAudioStartMs || _openedFresh(link);
  }

  /// 这次是从没对过、从开头起播的有声书：答复到了就跟过去，不看已经放了多久。
  bool _openedFresh(MediaServerBookLink link) =>
      !link.aligned &&
      switch (_openings[link.key]) {
        final _Opening opening => opening.positionMs <= _kAudioStartMs,
        null => false,
      };

  /// 取不取服务器的位置（见库文档「判定」）。
  bool _adopts(
    MediaServerBookLink link,
    _LocalSide side,
    _Opening? opening,
    MediaServerRemotePosition remote,
    int now,
  ) {
    final MediaServerPosition? local = side.position;
    final bool heard = opening == null
        ? side.hasPosition
        : opening.stampMs != 0 || opening.positionMs != 0;
    final int stamp = opening?.stampMs ?? side.stamp;
    final _LocalChange change = _localChange(link, heard ? stamp : null);
    if (change != _LocalChange.baselineVoid &&
        !_remoteMoved(link, remote.state)) {
      return false;
    }
    if (local == null) return true;
    // 从头起步的本机进度，戳新只说明刚打开过：两侧都不带戳交给同一个比较器，取更远的，
    // 谁已经读到的都不丢。服务器上已读完、本机又真听了一阵的是重听，不算接着读。
    if (_startedFresh(link, side, local) &&
        (opening != null || side.audioMs == null || !remote.position.atEnd)) {
      return _remoteWins(local, 0, remote, 0, now);
    }
    if (!heard || change == _LocalChange.none) return true;
    return _remoteWins(local, stamp, remote, remote.state.playedAtMs, now);
  }

  Future<void> _push(
    String account,
    MediaServerBookGateway gateway,
    MediaServerBookLink link,
    _LocalSide side,
    MediaServerPosition local,
    Map<String, MediaServerBookState> states,
    MediaServerBookState? remote,
    MediaServerBookSyncReport report,
  ) async {
    // 时刻必须晚于服务器现有的那条：分成多个条目的有声书靠它认「最近在听哪一条」，别的
    // 设备也靠它判新旧。
    final int playedAt = _stampAfter(
      remote?.playedAtMs ?? 0,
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
    int remoteStamp,
    int now,
  ) {
    final ({int positionMs, int updatedAtMs}) winner = resolvePositionLww(
      localPositionMs: local.value,
      localUpdatedAtMs: localStamp,
      remotePositionMs: remote.position.value,
      remoteUpdatedAtMs: remoteStamp,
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
      bookKey: book.bookKey,
      stamp: position?.updatedAt ?? 0,
      hasPosition: position != null,
      position: position == null
          ? null
          : bookPositionToServer(position, shape, link.unit),
      adopt: (MediaServerRemotePosition remote) async {
        final ({int sectionIndex, int normCharOffset})? target =
            serverPositionToBook(remote.position, shape, link.unit);
        if (target == null) return null;
        final ReaderProgressOutcome outcome = await adoptExternalProgress(
          _db,
          bookUid: book.uid,
          sectionIndex: target.sectionIndex,
          normCharOffset: target.normCharOffset,
          // 页式书的位置行恒带精确锚（缺席 = 「重置阅读状态」写回的开头）。
          charAnchor: paged
              ? const ReaderCharAnchor.exact(0)
              : ReaderCharAnchor.none,
          sourceStamp: remote.state.playedAtMs,
          decidedAgainst: position?.updatedAt ?? 0,
          raiseAboveLocal: true,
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
    int audioMsOf(MediaServerRemotePosition remote) =>
        serverPositionToAudiobook(remote.position, durations, link.tracks);
    return _LocalSide(
      lock: 'media-server-audio:$progressKey',
      progressKey: progressKey,
      bookKey: book.bookKey,
      stamp: position.updatedAtMs,
      hasPosition: _hasAudioPosition(position),
      audioMs: position.positionMs,
      audioMsOf: audioMsOf,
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
          positionMs: audioMsOf(remote),
          stampMs: stamp,
        );
        return landed ? stamp : null;
      },
    );
  }
}

/// 见 [MediaServerBookProgressSync.noteOpening]。
typedef _Opening = ({int stampMs, int positionMs});

/// 见 [MediaServerBookProgressSync._localChange]。
enum _LocalChange { none, moved, baselineVoid }

/// 一条归属的本机一侧：此刻的位置（服务器单位；没读过 / 换算不了为 null）、它的戳、把
/// 服务器位置落进本机的写口（比较后写入，返回落地的戳；本机已被改写返回 null）。
final class _LocalSide {
  const _LocalSide({
    required this.lock,
    required this.progressKey,
    required this.bookKey,
    required this.stamp,
    required this.hasPosition,
    required this.position,
    required this.adopt,
    this.audioMs,
    this.audioMsOf,
  });

  final String lock;
  final String progressKey;

  /// 读完标记（`EpubBooks.completedAt`）挂在哪一行；没有正文的有声书为 null。
  final String? bookKey;
  final int stamp;

  /// 本机有没有位置；有也可能换算不了（[position] 仍为 null，如重置成未读的行）。
  final bool hasPosition;
  final MediaServerPosition? position;

  /// 有声书：此刻的全书毫秒，与把服务器位置换成全书毫秒的口径；书为 null。
  final int? audioMs;
  final int Function(MediaServerRemotePosition remote)? audioMsOf;
  final Future<int?> Function(MediaServerRemotePosition remote) adopt;
}
