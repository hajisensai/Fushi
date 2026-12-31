import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/remote_video_client.dart'
    show RemoteDownloadCancelled, orRemoteDownloadCancelled;
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi_engine/sync/audiobook_partial_package.dart';
import 'package:fushi_engine/sync/kinds/host_capability.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi_engine/sync/sync_audiobook_playback.dart';

/// 从互联 host 取有声书包并装进本机：app 里**唯一**取整本有声书的入口（自动同步的拉取、
/// 书架的下载 / 下载更新 / 重新下载、对比弹窗）。
///
/// 本机已有这本书的一部分文件时先取增量包，只下新的那几章；host 不支持、一个文件都用不上、
/// 或下载期间某个要沿用的文件没了，就取整包。其余失败（断流、磁盘满、坏包）照旧抛给调用方：
/// 同一份包下次接着续传，换成整包只会更慢。
///
/// - [remoteIdentity] / [localIdentity]：host 与本机上这本书的 wire 身份（EPUB 有声书是
///   bookKey、纯字幕书是 uid）；本机还没有这本时 [localIdentity] 可为 null。
/// - [install]：把 [dest] 装进本机；装增量包时可能抛 [AudiobookReuseMissingException]，那时
///   会带着整包再调一次。
/// - [reuseLocal]：false = 用户点了「重新下载」，本机的文件可能就是坏的，整本重取。
/// - [fresh]：整包让 host 作废导出缓存。
/// - [cancelSignal]：完成 = 停下并抛 [RemoteDownloadCancelled]（`.part` 留着），[install] 开始
///   之后不再认。
///
/// 返回时 [dest] 是装进去的那份包，由调用方读完再删。
Future<void> fetchRemoteAudiobook({
  required InterconnectSyncBackend client,
  required SyncAssetPackageService packages,
  required String remoteIdentity,
  required String? localIdentity,
  required File dest,
  required Future<void> Function() install,
  SyncTransferProgress? onProgress,
  bool reuseLocal = true,
  bool fresh = false,
  Future<void>? cancelSignal,
}) async {
  final Set<AudiobookPackageFile> have = reuseLocal && localIdentity != null
      ? await orRemoteDownloadCancelled(
          reusableAudiobookFiles(client, packages, localIdentity),
          cancelSignal,
        )
      : const <AudiobookPackageFile>{};
  if (have.isNotEmpty) {
    try {
      if (await client.getRemoteAudiobookPartial(
        remoteIdentity,
        dest,
        have: have,
        onProgress: onProgress,
        cancelSignal: cancelSignal,
      )) {
        await install();
        return;
      }
    } on AudiobookReuseMissingException catch (e) {
      debugPrint('[RemoteAudiobookFetch] $e; fetching the whole package');
    } on SyncNotFoundError catch (e) {
      // host 忘了答应过的那份包（重启过 / 被挤掉）；书真的没了的话，下面照样 404。
      debugPrint('[RemoteAudiobookFetch] $e; fetching the whole package');
    }
    if (await dest.exists()) await dest.delete();
  }
  await client.getRemoteAudiobook(
    remoteIdentity,
    dest,
    onProgress: onProgress,
    fresh: fresh,
    cancelSignal: cancelSignal,
  );
  await install();
}

/// 本机有声书 [identity] 的文件里，可以和 host 商量「不必再传」的那些；host 不支持增量包时
/// 是空集，也就不去算哈希。
Future<Set<AudiobookPackageFile>> reusableAudiobookFiles(
  InterconnectSyncBackend client,
  SyncAssetPackageService packages,
  String identity,
) async {
  final Map<String, AudiobookPackageFile> own =
      (await client.hostCapabilities()).has(
        HostCapability.audiobookPartialPackage,
      )
      ? await packages.audiobookFileDigests(identity)
      : const <String, AudiobookPackageFile>{};
  // 超出一次能报的数量：整本照传，不拿半份清单冒充全部。
  return own.length > kAudiobookPartialMaxFiles
      ? const <AudiobookPackageFile>{}
      : own.values.toSet();
}
