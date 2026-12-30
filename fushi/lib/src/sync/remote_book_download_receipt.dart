/// 单本远端书下载的撤销凭据与撤销本身。
///
/// 操作返回时下载还没跑完，撤销载荷里只有任务 id；这次下载到底新建了哪本书、收尾时那本
/// 书是什么样，由下载边跑边按任务 id 落盘（[RemoteBookDownloadReceipts]，重启后仍能撤）。
///
/// 撤销只删**这次新插入的那一行**，且那本书从收尾到现在一点没变过：下载自己会写进对端的
/// 进度、标签、合集、有声书，所以「没用过」不能按「这些表是空的」判，而是把收尾那一刻的
/// 全部相关行摘要记下来，撤销时重算比对（[remoteBookStateDigest]）。读过、听过、加书签、
/// 改名、换封面、打标签……任何一样都会让摘要变，此时整本留下，不做「删一半」。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_image_index_cache.dart';
import 'package:fushi_failures/fushi_failures.dart' show parseUntrusted;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/sources/book_media_identifier.dart';
import 'package:fushi/src/sync/remote_book_download.dart'
    show RemoteBookLanding;

/// 只留最近这么多份凭据。
const int kRemoteBookReceiptKeep = 32;

/// 一次下载留下的凭据。
class RemoteBookDownloadReceipt {
  const RemoteBookDownloadReceipt({
    required this.finished,
    this.landing,
    this.digest,
  });

  /// 任务已收尾（成功 / 失败 / 取消）。false 且任务已不在 = app 在下载中途退出，之后
  /// 有没有动过这本书无从核对。
  final bool finished;

  /// 落地的那本书；null = 书没有入库。
  final RemoteBookLanding? landing;

  /// 收尾时那本书的 [remoteBookStateDigest]。
  final String? digest;

  Map<String, Object?> toJson() => <String, Object?>{
    'finished': finished,
    if (landing case final RemoteBookLanding l) ...<String, Object?>{
      'bookKey': l.bookKey,
      'uid': l.uid,
      'created': l.created,
    },
    'digest': ?digest,
  };

  static RemoteBookDownloadReceipt _fromJson(Object? raw) {
    final Map<Object?, Object?> json = raw! as Map<Object?, Object?>;
    final Object? bookKey = json['bookKey'];
    return RemoteBookDownloadReceipt(
      finished: json['finished'] == true,
      landing: bookKey is String
          ? (
              bookKey: bookKey,
              uid: json['uid']! as String,
              created: json['created'] == true,
            )
          : null,
      digest: json['digest'] as String?,
    );
  }
}

/// 凭据的落盘：`<root>/<任务 id>.json`。
class RemoteBookDownloadReceipts {
  const RemoteBookDownloadReceipts(this.root);

  final Directory root;

  File _file(String runId) => File(
    p.join(
      root.path,
      '${runId.replaceAll(RegExp('[^A-Za-z0-9_-]'), '_')}.json',
    ),
  );

  Future<void> write(String runId, RemoteBookDownloadReceipt receipt) async {
    await root.create(recursive: true);
    final File file = _file(runId);
    final File part = File('${file.path}.part');
    await part.writeAsString(jsonEncode(receipt.toJson()), flush: true);
    await part.rename(file.path);
  }

  Future<RemoteBookDownloadReceipt?> read(String runId) async {
    final File file = _file(runId);
    if (!await file.exists()) return null;
    return parseUntrusted(
      'remote book download receipt',
      jsonDecode(await file.readAsString()),
      RemoteBookDownloadReceipt._fromJson,
    );
  }

  /// 只留最近 [kRemoteBookReceiptKeep] 份。
  Future<void> prune() async {
    if (!await root.exists()) return;
    final List<(File, DateTime)> files = <(File, DateTime)>[
      for (final File file in (await root.list().toList()).whereType<File>())
        (file, (await file.stat()).modified),
    ]..sort(((File, DateTime) a, (File, DateTime) b) => b.$2.compareTo(a.$2));
    for (final (File file, _) in files.skip(kRemoteBookReceiptKeep)) {
      await file.delete();
    }
  }
}

/// 本机书 [bookKey] 此刻的状态摘要：库里与它有关的全部行（`bookStateRows`：书行、进度、
/// 书签、统计、标签、合集归属、有声书与听书断点、资料、打开记录、收藏句……）加上 [extra]
/// （不在这些表里的：自定义书名、自定义封面）。书不在返回 null。
Future<String?> remoteBookStateDigest(
  FushiDatabase db,
  String bookKey, {
  required List<Object?> extra,
}) async {
  final List<String>? rows = await db.bookStateRows(
    bookKey,
    mediaIds: <String>[bookMediaIdentifierFor(bookKey)],
  );
  if (rows == null) return null;
  return sha256
      .convert(utf8.encode(jsonEncode(<Object?>[extra, rows])))
      .toString();
}

/// 删掉下载新建的那本书（连同它带来的有声书登记）；书已不是原来那本、或收尾之后变过，
/// 返回 false 且什么都不动。比对与删除在同一个写事务里。不写删除墓碑：这不是「从所有
/// 设备删除」，对端那份照旧、还能再下载。文件由受管文件的回收器删。
Future<bool> removeDownloadedBookIfUnchanged(
  FushiDatabase db, {
  required RemoteBookLanding landing,
  required String digest,
  required List<Object?> Function() extra,
}) async {
  final EpubBookRow? removed = await db.writeLockedTransaction(() async {
    final EpubBookRow? row = await db.getEpubBook(landing.bookKey);
    if (row == null ||
        row.uid != landing.uid ||
        await remoteBookStateDigest(db, landing.bookKey, extra: extra()) !=
            digest) {
      return null;
    }
    await AudiobookRepository(
      db,
    ).deleteAudiobookIdentity(audiobookIdForBook(landing.bookKey));
    await db.deleteEpubBook(landing.bookKey);
    return row;
  });
  if (removed == null) return false;
  await deleteEpubImageIndexCache(
    rootRegistry.localPathOrEmpty(removed.extractDir),
  );
  return true;
}
