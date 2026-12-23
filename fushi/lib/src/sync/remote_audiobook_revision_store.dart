/// 「本机与互联对端上一次对齐时各是哪一版」的读写，以及记录入口：
/// [recordRemoteAudiobookPackageDownload]（书架手动下载 / 重新下载、同步 sweep 自动
/// 补拉、同步对比页补拉，整包下载导入成功后都经它记一次）与
/// [recordRemoteAudiobookPush]（同步 sweep 把本机那份推给 host 之后）。两者都记一对
/// 版本：host 的与本机的（[localAudiobookContent]），判定见
/// `decideRemoteAudiobookUpdate`。sweep 判出冲突经 [recordRemoteAudiobookConflict] 记下，
/// 书架上「保留本机这份」经 [RemoteAudiobookRevisionStore.keepLocalForConflict]。
///
/// 只读写数据库里的偏好行（同 `DeletePromptPreferenceStore`），不经
/// `PreferencesRepository` 的内存缓存：同步编排没有那个实例，绕开它写 DB 会让缓存
/// 读到旧值。
library;

import 'dart:io';

import 'package:fushi/src/sync/host_keyed_scope.dart';
import 'package:fushi/src/sync/remote_book_source_host.dart'
    show remoteBookSourceHost;
import 'package:fushi/src/sync/remote_audiobook_revision.dart';
import 'package:fushi/src/sync/remote_book_client.dart';
import 'package:fushi/src/sync/sync_repository.dart' show SyncRepository;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_audio/fushi_audio.dart'
    show AudiobookIdentityRows, loadAudiobookIdentityRowsByWireIdentity;
import 'package:fushi_core/fushi_core.dart'
    show AudiobookRow, FushiDatabase, SrtBookRow;
import 'package:fushi_engine/sync/audiobook_content_fingerprint.dart'
    show audiobookContentFingerprint;
import 'package:fushi_engine/sync/audiobook_content_revision.dart'
    show audiobookContentState;
import 'package:fushi_engine/sync/sync_asset_package_service.dart'
    show SyncAssetPackageService;

/// 设备本地偏好 [kInterconnectAudiobookRevisionsPrefKey] 的读写。
///
/// 记录的来源（[RemoteAudiobookRevisionRecord.sourceId]）由本类按「来源种类 | host 键」
/// 拼出，调用方不传裸 host：互联来源的 host 键只能来自 [HostKeyedScope]（经
/// `SyncRepository.updateHostKeyedState` 在库事务里按现读的配对账本规范化过），会话里
/// 可能已被配对写口并走的旧键写不进来（BUG-5747）。删除按本机身份键，不涉及 host。
class RemoteAudiobookRevisionStore {
  const RemoteAudiobookRevisionStore(this._db);

  final FushiDatabase _db;

  Future<RemoteAudiobookRevisionTable> load() async =>
      RemoteAudiobookRevisionTable.decode(
        await _db.getPref(kInterconnectAudiobookRevisionsPrefKey) ?? '',
      );

  /// 记下本机身份键 [key] 与互联 host（[scope] 规范化过的键）对齐时的一对版本：host 的
  /// [revision] 与本机的 [localRevision]（算不出时 null）。写在 [scope] 的库事务里。
  Future<void> recordHostedRevision(
    HostKeyedScope scope, {
    required String key,
    required String librarySourceId,
    required String revision,
    String? localRevision,
  }) => _rewrite(
    scope.db,
    (RemoteAudiobookRevisionTable next) => next.put(
      key,
      RemoteAudiobookRevisionRecord(
        sourceId: remoteAudiobookRevisionSourceId(librarySourceId, scope.key),
        revision: revision,
        localRevision: localRevision,
      ),
    ),
  );

  /// 同 [recordHostedRevision]，来源**不分 host**（云盘；或会话还没解析出 host 身份的
  /// 互联来源）：来源的 host 段为空，不会写进任何 host 键。
  Future<void> recordUnhostedRevision({
    required String key,
    required String librarySourceId,
    required String revision,
    String? localRevision,
  }) => _rewrite(
    _db,
    (RemoteAudiobookRevisionTable next) => next.put(
      key,
      RemoteAudiobookRevisionRecord(
        sourceId: remoteAudiobookRevisionSourceId(librarySourceId, null),
        revision: revision,
        localRevision: localRevision,
      ),
    ),
  );

  /// 记下本机身份键 [key] 与 host（[scope]，null = 不分 host 的来源）在 host 内容版本
  /// [conflictRevision] 上冲突。同一来源已有的对齐点原样保留（下一轮仍以它为准判定）；
  /// 用户之前对**同一版** host 内容选的「保留本机这份」也保留，host 换了版本就作废。
  Future<void> recordConflict(
    HostKeyedScope? scope, {
    required String key,
    required String librarySourceId,
    required String conflictRevision,
  }) {
    final String sourceId = remoteAudiobookRevisionSourceId(
      librarySourceId,
      scope?.key,
    );
    return _rewrite(scope?.db ?? _db, (RemoteAudiobookRevisionTable next) {
      final RemoteAudiobookRevisionRecord? base = next.of(key, sourceId);
      next.put(
        key,
        RemoteAudiobookRevisionRecord(
          sourceId: sourceId,
          revision: base?.revision,
          localRevision: base?.localRevision,
          conflictRevision: conflictRevision,
          keepLocal:
              base != null &&
              base.keepLocal &&
              base.conflictRevision == conflictRevision,
        ),
      );
    });
  }

  /// 书架「保留本机这份」：本机身份键 [key] 与来源 [sourceId]（书架显示的那台 host，
  /// [remoteAudiobookRevisionSource]）记着冲突时，标记下一轮 sweep 推本机这份。只对
  /// 这台 host 生效：与别的 host 的冲突各自选。没有冲突（sweep 之后已经解开）时什么都
  /// 不做，返回 false。
  Future<bool> keepLocalForConflict(
    String key, {
    required String sourceId,
  }) async {
    bool marked = false;
    await _rewrite(_db, (RemoteAudiobookRevisionTable next) {
      final RemoteAudiobookRevisionRecord? old = next.of(key, sourceId);
      if (old == null || old.conflictRevision == null) return;
      next.put(
        key,
        RemoteAudiobookRevisionRecord(
          sourceId: old.sourceId,
          revision: old.revision,
          localRevision: old.localRevision,
          conflictRevision: old.conflictRevision,
          keepLocal: true,
        ),
      );
      marked = true;
    });
    return marked;
  }

  /// 删掉本机身份键 [key] 与来源 [sourceId] 之间的记录（别的来源的不动）。
  Future<void> forgetRevision(String key, {required String sourceId}) =>
      _rewrite(
        _db,
        (RemoteAudiobookRevisionTable next) => next.remove(key, sourceId),
      );

  /// 整张表是一个偏好值，书架下载与同步 sweep 可能同时记不同的书：读改写放进一个
  /// 数据库事务（drift 在唯一写连接上串行化事务，内层 `setPref` 并入这个事务），
  /// 两次写不会互相覆盖。
  Future<void> _rewrite(
    FushiDatabase db,
    void Function(RemoteAudiobookRevisionTable next) edit,
  ) => db.transaction(() async {
    final RemoteAudiobookRevisionTable next =
        RemoteAudiobookRevisionTable.decode(
          await db.getPref(kInterconnectAudiobookRevisionsPrefKey) ?? '',
        );
    edit(next);
    await db.setPref(kInterconnectAudiobookRevisionsPrefKey, next.encode());
  });
}

/// 下载记录里的「来源」：来源种类 + 互联对端身份（[remoteBookSourceHost]）。互联的
/// 来源 id 对所有对端都是同一个常量，换配对另一台 host 后同一本书的内容版本天然
/// 不同（路径不同），只按来源 id 比会误报「有更新」。
Future<String> remoteAudiobookRevisionSource(
  FushiDatabase db,
  RemoteBookClient client,
) async => remoteAudiobookRevisionSourceId(
  client.remoteLibrarySourceId,
  await remoteBookSourceHost(db, client),
);

/// 记录来源的编码：`来源种类|host 键`（不分 host 的来源 host 段为空）。
String remoteAudiobookRevisionSourceId(String librarySourceId, String? host) =>
    '$librarySourceId|${host ?? ''}';

/// 本机一本有声书此刻的内容：版本（`audiobookContentState`，只跟本机自己比）与跨设备
/// 可比的指纹（`audiobookContentFingerprint`，只有 EPUB 有声书有）。
typedef LocalAudiobookContent = ({String revision, String? fingerprint});

/// 本机这本有声书此刻的 [LocalAudiobookContent]，按记录键
/// （[remoteAudiobookRevisionKeyForBook] / [remoteAudiobookRevisionKeyForSrt]）找本机的
/// 行；查无此书（或身份没有配对字幕行）返回 null。[withFingerprint] 为 false 时不算指纹
/// （要读全书 cue；只要版本的调用方不付这份钱）。
Future<LocalAudiobookContent?> localAudiobookContent(
  FushiDatabase db,
  String key, {
  bool withFingerprint = true,
}) async {
  final String? identity = remoteAudiobookWireIdentityOfKey(key);
  if (identity == null) return null;
  final AudiobookIdentityRows? rows =
      await loadAudiobookIdentityRowsByWireIdentity(db, identity);
  final SrtBookRow? srt = rows?.srtBook;
  if (rows == null || srt == null) return null;
  final String revision = (await audiobookContentState(
    db,
    audiobook: rows.audiobooksRow,
    srtBook: srt,
  )).revision;
  final AudiobookRow? audiobook = rows.audiobooksRow;
  return (
    revision: revision,
    fingerprint: withFingerprint && audiobook != null
        ? await audiobookContentFingerprint(
            db,
            audiobook: audiobook,
            srtBook: srt,
            revision: revision,
          )
        : null,
  );
}

/// [localAudiobookContent] 的版本那一半（不算指纹）。
Future<String?> localAudiobookContentRevision(
  FushiDatabase db,
  String key,
) async =>
    (await localAudiobookContent(db, key, withFingerprint: false))?.revision;

/// 一次**整包**有声书下载导入成功后，记下这一刻的对齐点：本机拿到的是 host 哪一版
/// 内容，以及导入后本机这份的内容版本。
///
/// host 的版本取自包本身（[package] 的 manifest `contentRevision`，host 打包时算的），
/// 不取书架缓存的清单：清单在 TTL 内可能比包旧。旧 host 打的包没有版本 → 不记（之后
/// 也就不提示、sweep 也不判更新）。只更新字幕的重新拉取**不**调这里：它没换音频，
/// 记下 host 当前版本会把「host 也换了音频」藏起来。
///
/// 记录失败不让已成功的下载变失败：记进错误日志，书只是少一次「有更新」提示。
Future<void> recordRemoteAudiobookPackageDownload({
  required FushiDatabase db,
  required RemoteBookClient client,
  required String key,
  required File package,
}) async {
  try {
    final String? revision =
        await SyncAssetPackageService.readAudioPackageContentRevision(package);
    if (revision == null) return;
    await _recordAlignment(
      db: db,
      client: client,
      key: key,
      hostRevision: revision,
      localRevision: await localAudiobookContentRevision(db, key),
    );
  } on Exception catch (e, stack) {
    ErrorLogService.instance.log(
      'recordRemoteAudiobookPackageDownload',
      e,
      stack,
    );
  }
}

/// 本机把自己的有声书整包**推给** host 成功后，记下这一刻的对齐点。
///
/// [hostRevision]：推送后 host 清单报的这本书的版本（host 落盘后按它自己的路径 /
/// 修改时刻重算，本机算不出来，只能推完再问一次）；旧 host 不报 = null，这时删掉与它
/// 的旧记录（没有记录 = 不提示、不判更新）。[localRevision]：打包**之前**算的本机版本——
/// 打包期间本机又改了的话，下一轮看到本机版本不同，再推一次，不会漏。
///
/// 失败不让已成功的推送变失败：记进错误日志，下一轮最多把两端当成「没有对齐记录」
/// 重新记一次。
Future<void> recordRemoteAudiobookPush({
  required FushiDatabase db,
  required RemoteBookClient client,
  required String key,
  required String? hostRevision,
  required String? localRevision,
}) async {
  try {
    if (hostRevision == null || hostRevision.isEmpty) {
      await RemoteAudiobookRevisionStore(db).forgetRevision(
        key,
        sourceId: await remoteAudiobookRevisionSource(db, client),
      );
      return;
    }
    await _recordAlignment(
      db: db,
      client: client,
      key: key,
      hostRevision: hostRevision,
      localRevision: localRevision,
    );
  } catch (e, stack) {
    ErrorLogService.instance.log('recordRemoteAudiobookPush', e, stack);
  }
}

/// sweep 判出冲突（`RemoteAudiobookUpdate.conflict`）时记下：host 此刻是
/// [hostRevision] 这一版。记账方式同 [_recordAlignment]（按 host 规范键）。
Future<void> recordRemoteAudiobookConflict({
  required FushiDatabase db,
  required RemoteBookClient client,
  required String key,
  required String hostRevision,
}) async {
  final RemoteAudiobookRevisionStore store = RemoteAudiobookRevisionStore(db);
  final String librarySourceId = client.remoteLibrarySourceId;
  final String? host = await remoteBookSourceHost(db, client);
  if (host == null) {
    await store.recordConflict(
      null,
      key: key,
      librarySourceId: librarySourceId,
      conflictRevision: hostRevision,
    );
    return;
  }
  await SyncRepository(db).updateHostKeyedState<void>(
    host,
    (HostKeyedScope scope) => store.recordConflict(
      scope,
      key: key,
      librarySourceId: librarySourceId,
      conflictRevision: hostRevision,
    ),
  );
}

/// sweep 判定两端是同一份时，把两端此刻的版本记成对齐点（不传输）。
Future<void> recordRemoteAudiobookAdopted({
  required FushiDatabase db,
  required RemoteBookClient client,
  required String key,
  required String hostRevision,
  required String localRevision,
}) async {
  try {
    await _recordAlignment(
      db: db,
      client: client,
      key: key,
      hostRevision: hostRevision,
      localRevision: localRevision,
    );
  } catch (e, stack) {
    ErrorLogService.instance.log('recordRemoteAudiobookAdopted', e, stack);
  }
}

/// 三个记录入口共用的写法：互联来源按 host 记账——在库事务里按现读的配对账本规范化
/// host 键再记（下载 / 推送整包期间配对写口可能已把会话的键并走）；这台 host 已被
/// 忘记就不记。会话还没解析出 host 身份的来源记成不分 host。
Future<void> _recordAlignment({
  required FushiDatabase db,
  required RemoteBookClient client,
  required String key,
  required String hostRevision,
  required String? localRevision,
}) async {
  final RemoteAudiobookRevisionStore store = RemoteAudiobookRevisionStore(db);
  final String librarySourceId = client.remoteLibrarySourceId;
  final String? host = await remoteBookSourceHost(db, client);
  if (host == null) {
    await store.recordUnhostedRevision(
      key: key,
      librarySourceId: librarySourceId,
      revision: hostRevision,
      localRevision: localRevision,
    );
    return;
  }
  await SyncRepository(db).updateHostKeyedState<void>(
    host,
    (HostKeyedScope scope) => store.recordHostedRevision(
      scope,
      key: key,
      librarySourceId: librarySourceId,
      revision: hostRevision,
      localRevision: localRevision,
    ),
  );
}
