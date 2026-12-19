/// 「本机与互联对端上一次对齐时各是哪一版」的读写，以及两个记录入口：
/// [recordRemoteAudiobookPackageDownload]（书架手动下载 / 重新下载、同步 sweep 自动
/// 补拉、同步对比页补拉，整包下载导入成功后都经它记一次）与
/// [recordRemoteAudiobookPush]（同步 sweep 把本机那份推给 host 之后）。两者都记一对
/// 版本：host 的与本机的（[localAudiobookContentRevision]），判定见
/// `decideRemoteAudiobookUpdate`。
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
import 'package:fushi_core/fushi_core.dart' show FushiDatabase, SrtBookRow;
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

  Future<Map<String, RemoteAudiobookRevisionRecord>> load() async =>
      decodeRemoteAudiobookRevisions(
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
    (Map<String, RemoteAudiobookRevisionRecord> next) =>
        next[key] = RemoteAudiobookRevisionRecord(
          sourceId: remoteAudiobookRevisionSourceId(librarySourceId, scope.key),
          revision: revision,
          localRevision: localRevision,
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
    (Map<String, RemoteAudiobookRevisionRecord> next) =>
        next[key] = RemoteAudiobookRevisionRecord(
          sourceId: remoteAudiobookRevisionSourceId(librarySourceId, null),
          revision: revision,
          localRevision: localRevision,
        ),
  );

  /// 删掉本机身份键 [key] 的下载版本记录。
  Future<void> forgetRevision(String key) => _rewrite(
    _db,
    (Map<String, RemoteAudiobookRevisionRecord> next) => next.remove(key),
  );

  /// 整张表是一个偏好值，书架下载与同步 sweep 可能同时记不同的书：读改写放进一个
  /// 数据库事务（drift 在唯一写连接上串行化事务，内层 `setPref` 并入这个事务），
  /// 两次写不会互相覆盖。
  Future<void> _rewrite(
    FushiDatabase db,
    void Function(Map<String, RemoteAudiobookRevisionRecord> next) edit,
  ) => db.transaction(() async {
    final Map<String, RemoteAudiobookRevisionRecord> next =
        Map<String, RemoteAudiobookRevisionRecord>.of(
          decodeRemoteAudiobookRevisions(
            await db.getPref(kInterconnectAudiobookRevisionsPrefKey) ?? '',
          ),
        );
    edit(next);
    await db.setPref(
      kInterconnectAudiobookRevisionsPrefKey,
      encodeRemoteAudiobookRevisions(next),
    );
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

/// 本机这本有声书此刻的内容版本（`audiobookContentState` 的 revision）。[rows] 是它的
/// 身份行；查无此书（或身份没有配对字幕行）返回 null。
Future<String?> localAudiobookContentRevisionOfRows(
  AudiobookIdentityRows? rows,
) async {
  final SrtBookRow? srt = rows?.srtBook;
  if (rows == null || srt == null) return null;
  return (await audiobookContentState(
    audiobook: rows.audiobooksRow,
    srtBook: srt,
  )).revision;
}

/// 同 [localAudiobookContentRevisionOfRows]，按记录键（[remoteAudiobookRevisionKeyForBook]
/// / [remoteAudiobookRevisionKeyForSrt]）找本机的行。
Future<String?> localAudiobookContentRevision(
  FushiDatabase db,
  String key,
) async {
  final String? identity = remoteAudiobookWireIdentityOfKey(key);
  if (identity == null) return null;
  return localAudiobookContentRevisionOfRows(
    await loadAudiobookIdentityRowsByWireIdentity(db, identity),
  );
}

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
  } catch (e, stack) {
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
/// 修改时刻重算，本机算不出来，只能推完再问一次）；旧 host 不报 = null，这时删掉旧
/// 记录（没有记录 = 不提示、不判更新）。[localRevision]：打包**之前**算的本机版本——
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
      await RemoteAudiobookRevisionStore(db).forgetRevision(key);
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

/// sweep 判定「没有可用的对齐记录」时，把两端此刻的版本记成对齐点（不传输）。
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
