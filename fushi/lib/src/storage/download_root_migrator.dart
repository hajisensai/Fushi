import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/storage/directory_move.dart';
import 'package:fushi/src/storage/download_layout.dart';

/// 搬已下载内容失败的类别（UI 据此选文案；细节在 [DownloadRootMoveReport.detail]）。
enum DownloadRootMoveFailure {
  /// 还有下载任务在往旧目录里写，先等它们结束 / 取消。
  busy,

  /// 新旧目录互相嵌套（搬着搬着把目标搬进自己）。
  nested,

  /// 某个域落到新目录失败（空间不足 / 权限 / 文件被占用）。**所有**域都已撤回：
  /// 旧目录、书库、下载根偏好都没动。
  copyFailed,

  /// 全部域已落到新目录，但提交新下载根（库里的偏好）失败。已落的域全部撤回，旧根原样
  /// 生效。
  commitFailed,
}

/// 一次搬移的结果。
class DownloadRootMoveReport {
  const DownloadRootMoveReport._({
    required this.movedDomains,
    required this.leftoverDirectories,
    this.failure,
    this.detail,
  });

  /// 成功（[leftoverDirectories] 可能非空：数据已在新目录，旧目录删不干净）。
  const DownloadRootMoveReport.success({
    required List<String> movedDomains,
    List<String> leftoverDirectories = const <String>[],
  }) : this._(
         movedDomains: movedDomains,
         leftoverDirectories: leftoverDirectories,
       );

  /// 失败：[failure] 非空，[detail] 是给人看的原因（路径 + 系统报错）。
  ///
  /// 搬移是全有或全无的，失败时没有任何域留在新目录，[movedDomains] 恒为空。
  const DownloadRootMoveReport.failed(
    DownloadRootMoveFailure failure, {
    String? detail,
  }) : this._(
         movedDomains: const <String>[],
         leftoverDirectories: const <String>[],
         failure: failure,
         detail: detail,
       );

  /// 已搬到新根的域（只在成功时非空）。
  final List<String> movedDomains;

  /// 搬完后没删掉的旧目录（文件被占用等）。数据已经在新目录、书库随下载根解析过去，
  /// 这些只是多占的空间，用户可以手动删。
  final List<String> leftoverDirectories;
  final DownloadRootMoveFailure? failure;
  final String? detail;

  bool get succeeded => failure == null;
}

/// 改下载根时可搬的下载域（[kMigratableDownloadDomains]：在线漫画、音乐插件）怎么处置。
///
/// 库里存逻辑路径（第 3 批 D2）：这两个域下的文件存 `fushi-root://downloads/<rel>`
/// （下载根只覆盖这两个域，fushi_core `kDownloadsRootTopLevelEntries`；torrent 与发现页下载
/// 不归下载根，换根时本来就留在原处）。所以换下载根只有两种处置，都不倒推路径：
///  - **搬**（[move]）：文件搬到新根，库里的行不动，提交新下载根后按新根解析；
///  - **不搬**（[detach]）：文件留在旧根，归下载根的行按旧位置的绝对路径重新判根
///    （落在 documents 等受管根里的归那个根，真正在库外的才是 `fushi-ext:`），之后不再随
///    下载根走。
///
/// 新下载根的值（偏好 `download_save_root`）就在库里，[move] 把「提交它」放在两阶段之间，
/// 照设计 §2.5 的文件步骤纪律（先落 → 提交值 → 再删源）：
///  1. **全部域落文件**（不删源）：目标不存在时先试 `rename`（同卷 O(1)）；跨卷或
///     目标已有内容时 [copyTreeMerging]。任何一个域失败 → 撤回本次所有已落的域
///     （rename 的改名回去、本次新建的目标目录删掉；目标原本就有的内容不碰，合并
///     复制的部分下次选同一目录时续上）→ [DownloadRootMoveFailure.copyFailed]。
///  2. **提交新下载根**（调用方给的 `commitRoot`，一个库事务）：失败 → 同样撤回已落的域
///     → [DownloadRootMoveFailure.commitFailed]。提交之前崩溃：库仍指旧根，旧根的文件
///     都还在（复制落地的源没删；rename 落地的域已在新根——下次选同一目录续上）。
///  3. **删旧目录**（只有复制落地的域需要）：删不掉记进
///     [DownloadRootMoveReport.leftoverDirectories]（数据已在新根、库已指新根）。
///
/// 撤回本身失败（改名回不去 / 删不掉）时把原因拼进 [DownloadRootMoveReport.detail]，
/// 不静默。调用方负责搬之前确认没有在写这些目录的下载任务（[busyReason]）。
class DownloadRootMigrator {
  DownloadRootMigrator({required this.database, List<String>? domains})
    : domains = domains ?? kMigratableDownloadDomains;

  final FushiDatabase database;
  final List<String> domains;

  /// 旧根下有没有任何一个可搬的域有文件（决定要不要问用户「搬不搬」）。
  Future<bool> hasMovableContent(String oldRoot) async {
    for (final String domain in domains) {
      if (await directoryHasFiles(
        Directory(DownloadLayout.domainPath(oldRoot, domain)),
      )) {
        return true;
      }
    }
    return false;
  }

  /// 把 [oldRoot] 下的各个域搬到 [newRoot]，落好后调 [commitRoot] 提交新下载根，再删旧
  /// 目录。[busyReason] 非空就拒绝（不动任何东西，也不提交）。
  Future<DownloadRootMoveReport> move({
    required String oldRoot,
    required String newRoot,
    required Future<void> Function() commitRoot,
    String? busyReason,
  }) async {
    if (busyReason != null) {
      return DownloadRootMoveReport.failed(
        DownloadRootMoveFailure.busy,
        detail: busyReason,
      );
    }
    final String from = p.normalize(oldRoot);
    final String to = p.normalize(newRoot);
    if (p.equals(from, to)) {
      await commitRoot();
      return const DownloadRootMoveReport.success(movedDomains: <String>[]);
    }
    for (final String domain in domains) {
      final String source = DownloadLayout.domainPath(from, domain);
      final String target = DownloadLayout.domainPath(to, domain);
      if (p.isWithin(source, to) ||
          p.equals(source, to) ||
          p.isWithin(target, from) ||
          p.equals(target, from)) {
        return DownloadRootMoveReport.failed(
          DownloadRootMoveFailure.nested,
          detail: '$from → $to',
        );
      }
    }
    // 1. 全部域落文件（不删源）。
    final List<_PlacedDomain> placed = <_PlacedDomain>[];
    for (final String domain in domains) {
      final Directory source = Directory(
        DownloadLayout.domainPath(from, domain),
      );
      final Directory target = Directory(DownloadLayout.domainPath(to, domain));
      if (!await directoryHasFiles(source)) continue;
      final bool targetExisted = await target.exists();
      bool renamed = false;
      try {
        await target.parent.create(recursive: true);
        if (!targetExisted) {
          try {
            await source.rename(target.path);
            renamed = true;
          } on FileSystemException {
            // 跨卷：走复制。
          }
        }
        if (!renamed) await copyTreeMerging(source, target);
      } on FileSystemException catch (error) {
        final List<String> rollback = await _rollback(<_PlacedDomain>[
          ...placed,
          _PlacedDomain(
            domain: domain,
            source: source,
            target: target,
            renamed: renamed,
            createdTarget: !targetExisted,
          ),
        ]);
        return DownloadRootMoveReport.failed(
          DownloadRootMoveFailure.copyFailed,
          detail: <String>[_describe(error), ...rollback].join('; '),
        );
      }
      placed.add(
        _PlacedDomain(
          domain: domain,
          source: source,
          target: target,
          renamed: renamed,
          createdTarget: !targetExisted,
        ),
      );
    }
    // 2. 提交新下载根。失败：撤回已落的域，库与旧根原样。
    try {
      await commitRoot();
    } on Exception catch (error) {
      final List<String> rollback = await _rollback(placed);
      return DownloadRootMoveReport.failed(
        DownloadRootMoveFailure.commitFailed,
        detail: <String>[error.toString(), ...rollback].join('; '),
      );
    }
    if (placed.isEmpty) {
      return const DownloadRootMoveReport.success(movedDomains: <String>[]);
    }

    // 3. 删旧目录（复制落地的域）。
    final List<String> leftovers = <String>[];
    for (final _PlacedDomain item in placed) {
      if (item.renamed) continue;
      try {
        await item.source.delete(recursive: true);
      } on FileSystemException {
        leftovers.add(item.source.path);
      }
    }
    return DownloadRootMoveReport.success(
      movedDomains: <String>[
        for (final _PlacedDomain item in placed) item.domain,
      ],
      leftoverDirectories: leftovers,
    );
  }

  /// 不搬：当前下载根里的产物留在原处。库里归下载根的行（只可能在可搬域下）先按当前根
  /// 解析成旧位置的绝对路径，再用「宿主根表 + 新下载根 [newRootPref]（空串 = 宿主默认下载
  /// 根）」拼出的换算器重新判根——和之后 [RootRegistry.toStored] 对同一个文件的判法是同一
  /// 份：默认下载根就在 documents 根里，旧位置在那里的行落回 `fushi-root://documents/…`
  /// （随数据根迁移整体搬走），真正在库外的才落 `fushi-ext:`。
  ///
  /// 必须在调用方提交新下载根的**同一个**库事务里调（先改行、再写偏好，一起提交）：两者
  /// 分开提交时，中间崩溃会让行与根对不上。新旧下载根解析到同一处时什么都不改。
  Future<void> detach({required String newRootPref}) async {
    final StorageRootTable hostRoots = rootRegistry.hostRoots;
    final DatabaseDefinedRoots current = await readDatabaseDefinedRoots(
      database,
    );
    final String trimmed = newRootPref.trim();
    final StoredPathMapper before = buildStoredPathMapper(hostRoots, current);
    final StoredPathMapper after = buildStoredPathMapper(
      hostRoots,
      DatabaseDefinedRoots(
        sources: current.sources,
        rejectedSources: current.rejectedSources,
        downloadSaveRoot: trimmed.isEmpty ? null : trimmed,
      ),
    );
    final StoredPath downloadsBase = RootedPath(StorageRootId.downloads, '');
    final String? oldBase = before.tryResolve(downloadsBase);
    final String? newBase = after.tryResolve(downloadsBase);
    if (oldBase == null || (newBase != null && p.equals(oldBase, newBase))) {
      return;
    }
    await rewriteAllStoredPaths(
      database,
      (StoredPath stored) => switch (stored) {
        RootedPath(root: StorageRootId.downloads) => after.classify(
          before.resolve(stored),
        ),
        _ => stored,
      },
    );
  }

  /// 撤回本次已落到新根的域（倒序）：rename 的改名回去，本次新建的目标目录删掉
  /// （目标原本就有的内容不碰）。返回撤回失败的原因（空 = 全部撤回）。
  static Future<List<String>> _rollback(List<_PlacedDomain> placed) async {
    final List<String> problems = <String>[];
    for (final _PlacedDomain item in placed.reversed) {
      try {
        if (item.renamed) {
          await item.target.rename(item.source.path);
        } else if (item.createdTarget && await item.target.exists()) {
          await item.target.delete(recursive: true);
        }
      } on FileSystemException catch (error) {
        problems.add(_describe(error));
      }
    }
    return problems;
  }

  static String _describe(FileSystemException error) {
    final String path = error.path ?? '';
    final String os = error.osError?.message ?? '';
    return <String>[
      error.message,
      if (path.isNotEmpty) path,
      if (os.isNotEmpty) os,
    ].join(' — ');
  }
}

/// 第 1 阶段已落到新根的一个域（撤回与删源用）。
class _PlacedDomain {
  const _PlacedDomain({
    required this.domain,
    required this.source,
    required this.target,
    required this.renamed,
    required this.createdTarget,
  });

  final String domain;
  final Directory source;
  final Directory target;

  /// 经 `rename` 落地（源已不在原处，撤回要改名回去）；false = 复制落地（源还在）。
  final bool renamed;

  /// 目标目录是本次新建的（撤回时整个删掉）；false = 目标原本就有内容，不碰。
  final bool createdTarget;
}
