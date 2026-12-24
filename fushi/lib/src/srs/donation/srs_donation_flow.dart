/// 一次捐赠：导出捐赠文件（`.revlog`）、附加文件与（用户同意了的话）内容文件到临时目录 → PUT 上传 `.revlog` →
/// PUT 附加文件 → PUT 内容文件 → 回服务端状态。界面只管展示阶段与进度。
///
/// [exportSrsDonationFileInBackground] 在一次性后台 isolate 里按句柄号重开一份只读副本导出、写盘
/// （fushi_engine srs_store_background.dart），UI isolate 只等结果；内容文件的明文只在那个 isolate 的内存里，
/// 交给 Rust 内核加密成 age 文件后才落盘。上传头里的复习数 / 卡片数取导出回的数量（与文件内容一致），不依赖页面上的
/// 预览，所以「旧格式提示」可以不等预览一键重传。
///
/// 附加文件与内容文件（都逐条按 id 对齐那份 `.revlog`）是可选的：它们上传失败不算捐赠失败，文件留在支持目录的
/// `srs_donation_pending/` 里（文件名带它对齐的 `.revlog` 的 updatedAt；内容文件只有密文），下次查服务端状态时
/// [retrySrsDonationPendingUploads] 补传；对齐的 `.revlog` 已被重传 / 撤回的，作废删掉。用户后来关掉了「词与查词数据」
/// 的，服务端上的内容文件立即删掉（[deleteSrsDonationContent]），待补传的内容文件不再传、直接删掉。
library;

import 'dart:io';

import 'package:fushi_core/sha256_digest.dart';
import 'package:fushi_engine/srs/apkg/srs_donation_content.dart'
    show srsDonationContentFileSuffix;
import 'package:fushi_engine/srs/apkg/srs_donation_export.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/srs/donation/srs_donation_client.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 捐赠进行到哪一步。
enum SrsDonationPhase { exporting, uploading }

/// 待补传附加文件 / 内容文件的根（区域 [AppStorageArea.srsDonationPending]；测试覆盖）。
Future<Directory> srsDonationPendingRoot() =>
    AppPaths.areaDirectory(AppStorageArea.srsDonationPending);

/// 这次捐赠带上内容文件（词与查词数据）：加密给 [recipient]（app 内常量），[excludedDeckIds] 里的牌组只留卡片 id。
/// [currentExcludedDeckIds] 现读名单：导出 / 上传途中名单又改过的，这份密文不再上传。
typedef SrsDonationContentPlan = ({
  String recipient,
  List<String> excludedDeckIds,
  List<String> Function() currentExcludedDeckIds,
});

/// 导出并上传。成功返回服务端状态；失败抛异常（[SrsDonationHttpException] 或导出错误），
/// 临时文件一律删掉。只有 `.revlog` 的失败算捐赠失败；附加文件 / 内容文件没传上的留给 [retrySrsDonationPendingUploads]。
/// [content] 为 null 时不导出内容文件（用户没同意 / 不可用），服务端上旧的内容文件随 `.revlog` 重传一并删掉。
Future<SrsDonationStatus> runSrsDonation({
  required SrsDbStore store,
  required SrsDonationClient client,
  required String appVersion,
  required void Function(SrsDonationPhase phase) onPhase,
  SrsDonationContentPlan? content,
  SrsDonationProgress? onProgress,
  Future<Directory> Function()? tempRoot,
  Future<Directory> Function()? pendingRoot,
}) async {
  final ({String donorId, String donorKey}) id = srsDonationIdentity(
    store.profileUid,
  );
  final Directory root = await (tempRoot ?? AppPaths.sessionTempDirectory)();
  final Directory staging = await root.createTemp('fushi_srs_donation_');
  try {
    onPhase(SrsDonationPhase.exporting);
    final String base = '${staging.path}${Platform.pathSeparator}${id.donorId}';
    final File file = File('$base.$srsDonationFileExtension');
    final File extras = File('$base.$srsDonationExtrasFileSuffix');
    final File? contentFile = content == null
        ? null
        : File('$base.$srsDonationContentFileSuffix');
    final SrsDonationCounts counts = await exportSrsDonationFileInBackground(
      store: store,
      file: file,
      extrasFile: extras,
      appVersion: appVersion,
      content: content == null
          ? null
          : SrsDonationContentRequest(
              path: contentFile!.path,
              recipient: content.recipient,
              excludedDeckIds: content.excludedDeckIds,
            ),
    );
    onPhase(SrsDonationPhase.uploading);
    return await uploadSrsDonationFiles(
      client: client,
      donorId: id.donorId,
      donorKey: id.donorKey,
      file: file,
      extras: extras,
      content: contentFile,
      currentExclusions: () => srsDonationExclusionsDigest(
        store,
        content?.currentExcludedDeckIds() ?? const <String>[],
      ),
      counts: counts,
      appVersion: appVersion,
      onProgress: onProgress,
      pendingRoot: pendingRoot,
    );
  } finally {
    try {
      await staging.delete(recursive: true);
    } on FileSystemException {
      // 临时目录由系统回收。
    }
  }
}

/// [runSrsDonation] 的上传一半：PUT `.revlog`（失败抛出 = 捐赠失败）→ 作废旧的待补传 → PUT 附加文件 → PUT 内容文件
/// （[content] 非 null 时）。后两个失败不抛：留到待补传目录、回已有的状态；409 / 413 / 415 说明对齐的 `.revlog` 已变或
/// 文件被拒，直接丢弃。
Future<SrsDonationStatus> uploadSrsDonationFiles({
  required SrsDonationClient client,
  required String donorId,
  required String donorKey,
  required File file,
  required File extras,
  File? content,
  required SrsDonationCounts counts,
  required Future<String> Function() currentExclusions,
  required String appVersion,
  SrsDonationProgress? onProgress,
  Future<Directory> Function()? pendingRoot,
}) async {
  SrsDonationStatus status = await client.upload(
    donorId: donorId,
    donorKey: donorKey,
    file: file,
    reviews: counts.reviewCount,
    cards: counts.cardCount,
    appVersion: appVersion,
    onProgress: onProgress,
  );
  // 新 .revlog 已就位：旧的待补传文件对齐的是旧 .revlog，作废。
  final Directory pending = await (pendingRoot ?? srsDonationPendingRoot)();
  await _discardPending(pending, donorId);
  final _SideVersion? version = _SideVersion.of(status);
  if (version == null) return status;
  for (final (_PendingKind kind, File? f) in <(_PendingKind, File?)>[
    (_PendingKind.extras, extras),
    (_PendingKind.content, content),
  ]) {
    if (f == null) continue;
    if (kind == _PendingKind.content &&
        !await _matchesExclusions(currentExclusions, counts.exclusionsDigest)) {
      continue;
    }
    try {
      status = await kind.upload(client, donorId, donorKey, f, version);
    } on SrsDonationHttpException catch (e, stack) {
      ErrorLogService.instance.log('runSrsDonation.${kind.name}', e, stack);
      if (!_dropPending(e.statusCode)) {
        await _keepPending(
          pending,
          donorId,
          kind,
          f,
          version,
          kind == _PendingKind.content ? counts.exclusionsDigest : '',
        );
      }
    }
  }
  return status;
}

/// 侧文件对齐的服务端版本：那份 `.revlog` 的 updatedAt 与内容撤回代号（[SrsDonationStatus.contentGen]）。待补传的文件
/// 记下它取自哪一版，补传时版本不同就作废：`.revlog` 重传 / 撤回过，或用户关掉过「词与查词数据」。
final class _SideVersion {
  const _SideVersion(this.revlogUpdatedAtMs, this.contentGen);

  final int revlogUpdatedAtMs;
  final int contentGen;

  /// 状态里的版本（没捐过为 null）。
  static _SideVersion? of(SrsDonationStatus status) {
    final DateTime? at = status.donation?.updatedAt;
    return at == null
        ? null
        : _SideVersion(at.millisecondsSinceEpoch, status.contentGen);
  }

  DateTime get revlogUpdatedAt =>
      DateTime.fromMillisecondsSinceEpoch(revlogUpdatedAtMs);

  @override
  bool operator ==(Object other) =>
      other is _SideVersion &&
      other.revlogUpdatedAtMs == revlogUpdatedAtMs &&
      other.contentGen == contentGen;

  @override
  int get hashCode => Object.hash(revlogUpdatedAtMs, contentGen);
}

/// 待补传的两种文件：附加文件与内容文件。都按服务端版本（[_SideVersion]）对齐、同一套补传 / 作废规则。
enum _PendingKind {
  extras(srsDonationExtrasFileSuffix),
  content(srsDonationContentFileSuffix);

  const _PendingKind(this.suffix);

  /// 文件名后缀（待补传文件 `<donorId>-<updatedAt>-<contentGen>[.<排除名单摘要>].<suffix>`）。
  final String suffix;

  Future<SrsDonationStatus> upload(
    SrsDonationClient client,
    String donorId,
    String donorKey,
    File file,
    _SideVersion version,
  ) => switch (this) {
    _PendingKind.extras => client.uploadExtras(
      donorId: donorId,
      donorKey: donorKey,
      file: file,
      revlogUpdatedAt: version.revlogUpdatedAt,
    ),
    _PendingKind.content => client.uploadContent(
      donorId: donorId,
      donorKey: donorKey,
      file: file,
      revlogUpdatedAt: version.revlogUpdatedAt,
      contentGen: version.contentGen,
    ),
  };

  /// 服务端说这份 `.revlog` 还缺这种文件。
  bool missingOn(SrsDonationStatus status) => switch (this) {
    _PendingKind.extras => status.needsExtras,
    _PendingKind.content => status.needsContent,
  };
}

/// 服务端状态说这份 `.revlog` 还缺附加文件 / 内容文件（[SrsDonationStatus.needsExtras] / [SrsDonationStatus.needsContent]）
/// 时，补传本机留着的那份；回最新状态。待补传的对不上服务端那份 `.revlog`（已重传 / 撤回），或服务端已有，删掉不传；
/// [contentAllowed] 为 false（用户已关掉「词与查词数据」/ 不可用）时待补传的内容文件直接删掉。网络失败留着下次再试。
/// 不抛异常（补传是尽力而为，不打扰界面）。
Future<SrsDonationStatus> retrySrsDonationPendingUploads({
  required SrsDonationClient client,
  required String donorId,
  required String donorKey,
  required SrsDonationStatus status,
  required bool contentAllowed,
  required Future<String> Function() currentExclusions,
  Future<Directory> Function()? pendingRoot,
}) async {
  SrsDonationStatus current = status;
  try {
    final Directory pending = await (pendingRoot ?? srsDonationPendingRoot)();
    for (final _PendingKind kind in _PendingKind.values) {
      final (File, _SideVersion, String)? kept = _findPending(
        pending,
        donorId,
        kind,
      );
      if (kept == null) continue;
      final (File file, _SideVersion keptFor, String digest) = kept;
      // 版本取自留下这份文件时的状态，不取现在的：期间关掉过「词与查词数据」（代号变了）的内容文件不再传。
      if ((kind == _PendingKind.content && !contentAllowed) ||
          !kind.missingOn(current) ||
          _SideVersion.of(current) != keptFor ||
          (kind == _PendingKind.content &&
              !await _matchesExclusions(currentExclusions, digest))) {
        await _discardPending(pending, donorId, kind: kind);
        continue;
      }
      try {
        current = await kind.upload(client, donorId, donorKey, file, keptFor);
        await _discardPending(pending, donorId, kind: kind);
      } on SrsDonationHttpException catch (e) {
        if (_dropPending(e.statusCode)) {
          await _discardPending(pending, donorId, kind: kind);
        }
      }
    }
  } on FileSystemException catch (e, stack) {
    ErrorLogService.instance.log('retrySrsDonationPendingUploads', e, stack);
  }
  return current;
}

/// 关掉「词与查词数据」：立即删服务端上的内容文件（`DELETE …/content`，幂等），删成了再丢掉本机待补传的内容文件；
/// 回删除后的服务端状态。删失败抛 [SrsDonationHttpException]，本机什么都不动——调用方据此不改偏好，让「包含」与服务端上
/// 还有数据保持一致，用户重试。
Future<SrsDonationStatus> deleteSrsDonationContent({
  required SrsDonationClient client,
  required String donorId,
  required String donorKey,
  Future<Directory> Function()? pendingRoot,
}) async {
  final SrsDonationStatus status = await client.deleteContent(
    donorId: donorId,
    donorKey: donorKey,
  );
  try {
    await _discardPending(
      await (pendingRoot ?? srsDonationPendingRoot)(),
      donorId,
      kind: _PendingKind.content,
    );
  } on FileSystemException catch (e, stack) {
    // 删不掉的待补传内容文件不会再传：补传前按偏好（已不包含）丢弃。
    ErrorLogService.instance.log('deleteSrsDonationContent', e, stack);
  }
  return status;
}

/// 撤回后删掉本机全部待补传文件（服务端那边一并删了）。
Future<void> discardSrsDonationPendingUploads(
  String donorId, {
  Future<Directory> Function()? pendingRoot,
}) async {
  try {
    await _discardPending(
      await (pendingRoot ?? srsDonationPendingRoot)(),
      donorId,
    );
  } on FileSystemException catch (e, stack) {
    ErrorLogService.instance.log('discardSrsDonationPendingUploads', e, stack);
  }
}

/// 这份文件再传也没用：409 = 对齐的 `.revlog` 已重传 / 撤回，413 / 415 = 文件本身被拒。其余（网络、5xx、
/// 429、还没升级的服务端回的 400 / 404）留着下次补传。
bool _dropPending(int? statusCode) =>
    statusCode == kSrsDonationExtrasStaleStatus ||
    statusCode == HttpStatus.requestEntityTooLarge ||
    statusCode == HttpStatus.unsupportedMediaType;

/// 读库失败也不能冒险发送一份可能已不合规的密文。
Future<bool> _matchesExclusions(
  Future<String> Function() read,
  String digest,
) async {
  try {
    return await read() == digest;
  } on Exception catch (e, stack) {
    ErrorLogService.instance.log('SrsDonation.exclusions', e, stack);
    return false;
  }
}

/// 待补传文件名：`<donorId>-<对齐的 .revlog 的 updatedAt 毫秒>-<内容撤回代号>[.<排除名单摘要>].<后缀>`。
String _pendingName(
  String donorId,
  _PendingKind kind,
  _SideVersion v,
  String digest,
) =>
    '$donorId-${v.revlogUpdatedAtMs}-${v.contentGen}'
    '${digest.isEmpty ? '' : '.$digest'}.${kind.suffix}';

/// 找 [donorId] 待补传的 [kind] 文件、它对齐的版本与排除名单摘要。不带代号的旧名（迁移 0037 之前的版本留下的）不认：它说
/// 不清取自哪一版，作废（[_discardPending] 按前缀删）。
(File, _SideVersion, String)? _findPending(
  Directory pending,
  String donorId,
  _PendingKind kind,
) {
  if (!pending.existsSync()) return null;
  final RegExp re = RegExp(
    '^${RegExp.escape(donorId)}-(\\d{1,15})-(\\d{1,15})\\.'
    '(?:($kSha256HexPattern)\\.)?${RegExp.escape(kind.suffix)}\$',
  );
  for (final FileSystemEntity e in pending.listSync()) {
    if (e is! File) continue;
    final RegExpMatch? m = re.firstMatch(e.uri.pathSegments.last);
    if (m != null) {
      return (
        e,
        _SideVersion(int.parse(m.group(1)!), int.parse(m.group(2)!)),
        m.group(3) ?? '',
      );
    }
  }
  return null;
}

/// 删掉 [donorId] 的待补传文件：[kind] 为 null 时两种都删。
Future<void> _discardPending(
  Directory pending,
  String donorId, {
  _PendingKind? kind,
}) async {
  if (!pending.existsSync()) return;
  final String prefix = '$donorId-';
  for (final FileSystemEntity e in pending.listSync()) {
    final String name = e.uri.pathSegments.last;
    if (e is File &&
        name.startsWith(prefix) &&
        (kind == null || name.endsWith('.${kind.suffix}'))) {
      try {
        await e.delete();
      } on FileSystemException {
        // 删不掉的下次补传时按 updatedAt 对不上再删。
      }
    }
  }
}

Future<void> _keepPending(
  Directory pending,
  String donorId,
  _PendingKind kind,
  File file,
  _SideVersion version,
  String digest,
) async {
  try {
    await pending.create(recursive: true);
    await file.copy(
      '${pending.path}${Platform.pathSeparator}'
      '${_pendingName(donorId, kind, version, digest)}',
    );
  } on FileSystemException catch (e, stack) {
    // 留不住就算了：这次捐赠只少了这份文件，下次捐赠会重新带上。
    ErrorLogService.instance.log('runSrsDonation.keepPending', e, stack);
  }
}
