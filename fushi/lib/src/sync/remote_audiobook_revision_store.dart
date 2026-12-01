/// 「从互联对端下载的有声书是哪一版」的读写，以及**唯一**的记录入口
/// [recordRemoteAudiobookPackageDownload]：书架手动下载 / 重新下载、同步 sweep 自动
/// 补拉、同步对比页补拉，整包下载导入成功后都经它记一次。本机把自己那份推给 host
/// 后经 [forgetRemoteAudiobookRevisionAfterPush] 作废旧记录。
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
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi_engine/sync/sync_asset_package_service.dart'
    show SyncAssetPackageService;

/// 设备本地偏好 [kInterconnectAudiobookRevisionsPrefKey] 的读写。
class RemoteAudiobookRevisionStore {
  const RemoteAudiobookRevisionStore(this._db);

  final FushiDatabase _db;

  Future<Map<String, RemoteAudiobookRevisionRecord>> load() async =>
      decodeRemoteAudiobookRevisions(
        await _db.getPref(kInterconnectAudiobookRevisionsPrefKey) ?? '',
      );

  /// 记下（[record] 非空）或删掉（null）本机身份键 [key] 的下载版本。
  ///
  /// 整张表是一个偏好值，书架下载与同步 sweep 可能同时记不同的书：读改写放进一个
  /// 数据库事务（drift 在唯一写连接上串行化事务，内层 `setPref` 并入这个事务），
  /// 两次写不会互相覆盖。
  Future<void> put(String key, RemoteAudiobookRevisionRecord? record) =>
      _db.transaction(() async {
        final Map<String, RemoteAudiobookRevisionRecord> next =
            Map<String, RemoteAudiobookRevisionRecord>.of(await load());
        if (record == null) {
          next.remove(key);
        } else {
          next[key] = record;
        }
        await _db.setPref(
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
) async => _revisionSource(client, await remoteBookSourceHost(db, client));

String _revisionSource(RemoteBookClient client, String? host) =>
    '${client.remoteLibrarySourceId}|${host ?? ''}';

/// 一次**整包**有声书下载导入成功后，记下本机拿到的是 host 哪一版内容。
///
/// 版本取自包本身（[package] 的 manifest `contentRevision`，host 打包时算的），不取
/// 书架缓存的清单：清单在 TTL 内可能比包旧。旧 host 打的包没有版本 → 不记（之后也就
/// 不提示）。只更新字幕的重新拉取**不**调这里：它没换音频，记下 host 当前版本会把
/// 「host 也换了音频」藏起来。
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
    final RemoteAudiobookRevisionStore store = RemoteAudiobookRevisionStore(db);
    Future<void> put(String? host) => store.put(
      key,
      RemoteAudiobookRevisionRecord(
        sourceId: _revisionSource(client, host),
        revision: revision,
      ),
    );
    final String? host = await remoteBookSourceHost(db, client);
    if (host == null) {
      await put(null);
      return;
    }
    // 互联来源按 host 记账：在库事务里按现读的配对账本规范化 host 键再记（下载整包
    // 期间配对写口可能已把会话的键并走）；这台 host 已被忘记就不记。
    await SyncRepository(db).updateHostKeyedState<void>(
      host,
      (HostKeyedScope scope) => put(scope.key),
    );
  } catch (e, stack) {
    ErrorLogService.instance.log(
      'recordRemoteAudiobookPackageDownload',
      e,
      stack,
    );
  }
}

/// 本机把自己的有声书整包**推给** host 成功后，作废这本书的下载版本记录。
///
/// 推完 host 上那份就是本机这份；若这台设备以前从 host 下载过这本（记过 host 当时
/// 的版本），旧记录与 host 新算出的版本必然不同，书架会把本机自己的推送误报成
/// 「对端有更新」。推送包的 manifest 版本由 host 落盘后重算（路径 / mtime 都换了），
/// 本机算不出来，所以只能删掉：没有记录 = 不提示，与旧 host 下载的书同语义。
///
/// 失败不让已成功的推送变失败：记进错误日志，最多多一次误报提示。
Future<void> forgetRemoteAudiobookRevisionAfterPush({
  required FushiDatabase db,
  required String key,
}) async {
  try {
    await RemoteAudiobookRevisionStore(db).put(key, null);
  } catch (e, stack) {
    ErrorLogService.instance.log(
      'forgetRemoteAudiobookRevisionAfterPush',
      e,
      stack,
    );
  }
}
