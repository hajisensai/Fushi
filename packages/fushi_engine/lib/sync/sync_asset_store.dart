import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/sync/remote_json.dart';

/// 后端命名空间下的一个条目（资产文件或子命名空间）。
class AssetEntry {
  const AssetEntry({
    required this.id,
    required this.name,
    this.isFolder = false,
    this.sizeBytes,
    this.revision,
    this.modifiedAt,
  });

  /// 后端原生定位符：Drive/OneDrive 的不透明 id、WebDAV 的绝对 href、
  /// Dropbox/FTP/SFTP 的路径字符串。对调用方不透明。
  final String id;

  /// 业务可见名（如 `content.epub` / `<bookKey>` / `<name>.fushidict`）。
  final String name;

  /// 该条目是子命名空间（文件夹）而非资产文件。
  final bool isFolder;

  /// 字节数；后端不提供时为 null（如 WebDAV PROPFIND 不返回大小）。
  final int? sizeBytes;

  /// 后端**自己声明**的内容版本标记：内容哈希（Drive `md5Checksum`、Dropbox
  /// `content_hash`、OneDrive `quickXorHash`/`sha1Hash`）或服务端变更令牌
  /// （OneDrive `cTag`、WebDAV `getetag`）。契约：内容一变它必须变；对调用方不透明，
  /// 只能拿来比较相等。
  ///
  /// null = 后端给不出这样的保证，调用方必须当作「可能变了」。FTP / SFTP 只有秒级
  /// （FTP 的 LIST 甚至是分钟级）修改时间 + 大小，同一秒内写入等长新内容会撞成同一
  /// 个值，所以那两个后端不拿它们拼标记，一律给 null。
  final String? revision;

  /// 服务端修改时间（毫秒，UTC），由各后端从列目录元数据映射；拿不到为 null。
  /// SRS 同步用它做服务器时间 S（写探针文件再读回），见 docs/specs/2026-10-14-fushi-srs-design.md 铁律 F。
  /// 注意：Nextcloud 等 WebDAV 允许客户端经 X-OC-MTime 自报修改时间，本仓写入不带这个头，所以仍是服务器时间。
  final int? modifiedAt;
}

/// 单个文件传输的进度回调。
///
/// [fraction] 是 0..1 的完成比例；[bytesDone] 是本文件已传输的字节数——传输层
/// 数得出就带上（同步进度据此算速率），数不出（一次性写入等）就省略。
///
/// 第二个参数是**可选位置参数**：实现方覆盖时仍可把参数声明成
/// `void Function(double)?`（函数参数逆变，合法覆盖），只报比例的后端与测试替身
/// 不必改；调用方传入的闭包则须接受两个参数。
typedef SyncTransferProgress = void Function(double fraction, [int? bytesDone]);

/// 把只关心比例的回调接到 [SyncTransferProgress] 参数上（丢弃字节数）。
SyncTransferProgress? syncTransferFractionOnly(
  void Function(double fraction)? onProgress,
) => onProgress == null ? null : (double f, [int? _]) => onProgress(f);

/// [SyncAssetStore.getBytesAsset] 一次读进内存的上限（256 MiB）。
///
/// 聚合快照是这条路径上最大的东西：统计量大的多设备用户已有超过 10 MiB 的快照
/// （OneDrive 上传要走分片会话，见反馈 UHkG_OhDxQ），所以不能沿用 JSON 元数据文件的
/// 10 MiB 上限；但也不能不设防，否则坏 / 恶意远端能把进程内存撑爆。
const int kSyncBytesAssetMaxBytes = 256 * 1024 * 1024;

/// [SyncAssetStore.getBytesAsset] 读到的资产超过上限（[kSyncBytesAssetMaxBytes]）。
///
/// 不是传输故障、重试也没用：坏 / 恶意远端放了一份超大文件。各后端原样抛出，不映射
/// 成「不存在」（null），调用方据此报错而不是当作对端没有这份资产。
class SyncAssetTooLarge implements Exception {
  const SyncAssetTooLarge(this.assetId, this.maxBytes);

  final String assetId;
  final int maxBytes;

  @override
  String toString() =>
      'SyncAssetTooLarge: $assetId exceeds the $maxBytes byte limit';
}

/// 把 [source] 整份收进内存，累计超过 [maxBytes] 就立刻抛 [SyncAssetTooLarge]
/// （跳出 `await for` 即取消上游订阅，连接 / 文件句柄随之关闭，不再往下收）。
///
/// [declaredLength] 是来源事先声明的长度（HTTP `Content-Length`、文件 / 远端
/// stat 的大小）：给了且已超限就一个字节都不收。声明值只用来提前拒，不用来放行——
/// 实际收到的字节照样逐块计数（声明可能是错的或撒谎）。
///
/// 所有 [SyncAssetStore.getBytesAsset] 实现共用这一处计数，上限契约只写一次。
Future<Uint8List> readSyncAssetBytesCapped(
  Stream<List<int>> source, {
  required String assetId,
  int maxBytes = kSyncBytesAssetMaxBytes,
  int? declaredLength,
}) async {
  if (declaredLength != null && declaredLength > maxBytes) {
    throw SyncAssetTooLarge(assetId, maxBytes);
  }
  final BytesBuilder builder = BytesBuilder(copy: false);
  await for (final List<int> chunk in source) {
    if (builder.length + chunk.length > maxBytes) {
      throw SyncAssetTooLarge(assetId, maxBytes);
    }
    builder.add(chunk);
  }
  return builder.takeBytes();
}

/// 与业务无关的资产存取层：在“命名空间”（文件夹/前缀）下存/取/列二进制资产，
/// 外加通用 JSON 读写与小资产的整份字节读写。每个 `SyncBackend` 都实现它，供同步编排器统一调用。
abstract class SyncAssetStore {
  /// 确保根下存在名为 [name] 的顶层命名空间，返回其原生定位符。
  Future<String> ensureNamespace(String name);

  /// 在 [parentId] 命名空间下确保存在子命名空间 [name]，返回其原生定位符。
  Future<String> ensureFolder(String parentId, String name);

  /// 列出 [namespaceId] 下的直接子项（资产文件 + 子命名空间），不递归。
  Future<List<AssetEntry>> listChildren(String namespaceId);

  /// 在 [namespaceId] 下按名查找资产，未找到返回 null。
  Future<AssetEntry?> findAsset(String namespaceId, String name);

  /// 上传本地 [file] 为 [namespaceId] 下名为 [name] 的资产。
  Future<void> putAsset(
    String namespaceId,
    String name,
    File file, {
    SyncTransferProgress? onProgress,
  });

  /// 下载 [assetId] 指向的资产到 [destination]。
  Future<void> getAsset(
    String assetId,
    File destination, {
    SyncTransferProgress? onProgress,
  });

  /// 后端的 JSON 读取**原语**：[assetId] 指向的 JSON 资产解码后的文档；不存在或非
  /// JSON 返回 null。
  ///
  /// 消费方不直接调它，一律走 [SyncAssetJson.readJsonAsset]（文档只在解析回调里
  /// 可见、形状不符定型成 [FormatException]）；直接调用只允许出现在转发它的实现里
  /// （fushi_lints `fushi_remote_json_parse` 钉住）。
  Future<Object?> getJsonAsset(String assetId);

  /// 把 [assetId] 指向的小资产整份读进内存，返回**原样字节**（不解码）。
  ///
  /// 给「内容要交给别的 isolate 解码」的调用方用（聚合快照，BUG-5159）：走
  /// [getJsonAsset] 会在调用方（app 里即 UI isolate）做整份 UTF-8 + JSON 解码。
  /// 不存在时返回 null，或像 [getJsonAsset] 一样抛错（随后端：HTTP 类后端把 404
  /// 报成错误），调用方两种都要接住。超过 [kSyncBytesAssetMaxBytes] 一律抛错、
  /// 不整份读进内存（能边收边计数的后端用 [readSyncAssetBytesCapped]，只能落临时
  /// 文件的后端先看大小），防止坏 / 恶意远端把进程撑爆。
  Future<Uint8List?> getBytesAsset(String assetId);

  /// 在 [namespaceId] 下把 [bytes] 原样写成名为 [name] 的资产（覆盖）。与
  /// [getBytesAsset] 配对；调用方自己负责编码。
  Future<void> putBytesAsset(String namespaceId, String name, Uint8List bytes);

  /// 在 [namespaceId] 下写入名为 [name] 的 JSON 资产（覆盖）。
  Future<void> putJsonAsset(String namespaceId, String name, Object? json);

  /// 删除 [id] 指向的资产或命名空间。[isFolder] 为 true 时按“文件夹”语义递归删除
  /// 其下全部内容。幂等：目标不存在视为成功（不抛）；其它错误（网络/权限/协议）
  /// 必须向上抛出，供调用方（UI）如实提示失败。
  ///
  /// 例外：FTP 后端因 ftpconnect 只回 bool、无法区分“不存在”与“真失败”，删除不
  /// 存在的目标会报错而非静默成功——即 FTP 不保证幂等（宁可暴露真错也不假装成功）。
  ///
  /// 删除是不可逆的远端副作用，调用方必须已向用户确认。
  Future<void> deleteAsset(String id, {bool isFolder = false});
}

/// 可选能力：同一文件夹里允许多个同名文件的后端（Google Drive）。
///
/// - [createAsset]：调用方已确认不重名时直接创建，跳过后端内置的「先按名查再决定更新或
///   新建」（Drive 的 `_findFileId`），每个文件少一次远端查询；
/// - [findAssets]：同名文件的**全部**定位符。[SyncAssetStore.findAsset] 只给其中一个，拿它
///   删旧文件会留下别的同名副本，[createAsset] 的前提就不成立。两个方法绑在同一个能力里，
///   能「不查重直接建」的后端就一定答得出「全部同名文件」。
///
/// 调用方一般不直接用 [findAssets]，走 [SyncAssetSameName]（没有这个能力的后端同名只有一份）。
abstract interface class SyncAssetCreateStore {
  /// [namespaceId] 下全部名为 [name] 的文件（不含文件夹），没有为空列表。
  Future<List<AssetEntry>> findAssets(String namespaceId, String name);

  /// 在 [namespaceId] 下新建名为 [name] 的资产（调用方保证不重名）。
  Future<void> createAsset(
    String namespaceId,
    String name,
    File file, {
    SyncTransferProgress? onProgress,
  });
}

/// 按名找 / 删**全部**同名文件。覆盖写与删除一律走这里，不用「[SyncAssetStore.findAsset]
/// 找一个、删一个」：Google Drive 允许同名文件，那样会留下旧副本，之后按名读还可能读到它。
extension SyncAssetSameName on SyncAssetStore {
  /// [namespaceId] 下全部名为 [name] 的文件。
  Future<List<AssetEntry>> findAssetsNamed(
    String namespaceId,
    String name,
  ) async {
    final SyncAssetStore store = this;
    if (store case final SyncAssetCreateStore multi) {
      return multi.findAssets(namespaceId, name);
    }
    final AssetEntry? only = await store.findAsset(namespaceId, name);
    return <AssetEntry>[?only];
  }

  /// 删掉 [namespaceId] 下全部名为 [name] 的文件（没有就什么都不做）。
  Future<void> deleteAssetsNamed(String namespaceId, String name) async {
    for (final AssetEntry a in await findAssetsNamed(namespaceId, name)) {
      await deleteAsset(a.id);
    }
  }
}

/// [SyncAssetStore] 的 JSON 资产取值入口：读原语 [SyncAssetStore.getJsonAsset]，把文档
/// 交给 [parse]（经 [parseRemoteJson]：形状不符 → [FormatException]）。
extension SyncAssetJson on SyncAssetStore {
  /// 读 [assetId] 并按 [parse] 解析；资产不存在或不是 JSON → null。[parse] 的结果
  /// 类型不得是原始 JSON（fushi_lints `fushi_remote_json_parse`）。
  Future<T?> readJsonAsset<T extends Object>(
    String assetId,
    T Function(Object? json) parse,
  ) async {
    final Object? document = await getJsonAsset(assetId);
    if (document == null) return null;
    return parseRemoteJson(assetId, document, parse);
  }
}
