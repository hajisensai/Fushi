/// 存储条目的所有者（架构重构 D1：`StorageAreaOwner`）。
///
/// 「这块数据是什么、占哪些路径、能不能删、怎么删、删之前问用户什么」是**所有者**的
/// 知识。以前存储页把它重新编码了好几遍：扫描器按各所有者的落盘规则反推路径，
/// `StorageEntryKind` 上有三个 switch（删除分流 / 标题 / 确认文案），还有一条专门的
/// 互联分支。现在：
///
/// - [StorageAreaOwner] 枚举自己的条目（[StorageClaim]：身份、名字、路径、条目级可删
///   性）。路径来自所有者写盘时用的同一套函数，扫描器不再猜。
/// - [StorageEntryOwner] 是一条明细的删除原语与呈现：标题、确认文案、能否此刻执行、
///   删除。明细（[StorageEntryUsage]）直接带着它，页面与控制通道只调它，不按种类分流。
/// - 扫描器（`storage_usage_service.dart`）只做两件事：把路径求和，再用「区域根的直接
///   子项减去已认领的」生成没人认领的行。
///
/// 本文件只有类型，不带文案与任何具体所有者；具体所有者在
/// `settings/storage_owners.dart`。
library;

import 'dart:io';

import 'package:flutter/foundation.dart' show Listenable;
import 'package:fushi_engine/foundation/storage_area.dart';

/// 目录求和 / 列举的执行环境（默认 `Isolate.run`；widget 测试的 FakeAsync 区里真
/// isolate 永不完成，测试注同步执行版 `<R>(f) async => f()`）。
typedef StorageIsolateRunner = Future<R> Function<R>(R Function() computation);

/// 一次删除的结果：[failure] 为 null = 全部成功；[changed] = 磁盘确实变了
/// （部分成功也要重扫）。
class StorageEntryDeleteOutcome {
  const StorageEntryDeleteOutcome({
    required this.failure,
    required this.changed,
  });

  /// 原语只报「失败原因 / null」时的统一换算。
  const StorageEntryDeleteOutcome.of(this.failure) : changed = failure == null;

  final String? failure;
  final bool changed;
}

/// 删除前给用户看的确认内容（文案由所有者给，页面只负责弹框）。
class StorageDeletePrompt {
  const StorageDeletePrompt({required this.body, this.actionLabel});

  /// 确认框正文：说清楚删掉的是什么、还能不能找回。
  final String body;

  /// 动作的名字。非 null = 这不是「删某个对象」而是一次整批动作（例如「立即清理」）：
  /// 明细行给文字按钮、确认框用它当确认键；null = 普通的删除图标与「删除」。
  final String? actionLabel;
}

/// 一条明细的所有者：删除原语与呈现。
///
/// 实现方是各域自己的删除链（书走 `ReaderFushiSource.deleteBook`、词典走
/// `AppModel.deleteDictionary`…），页面与控制通道经 [deleteStorageEntry] 调它。
abstract class StorageEntryOwner {
  const StorageEntryOwner();

  /// 控制通道 `storage.cli.entries` 的 `kind` 列（线上名，冻结）。
  String wireKindOf(StorageEntryUsage entry);

  /// 显示名。默认用条目自带的 label；聚合条目按个数翻译。
  String titleOf(StorageEntryUsage entry) => entry.label;

  /// 删除前的确认内容。只会对可删的明细调用。
  StorageDeletePrompt promptOf(StorageEntryUsage entry);

  /// 这条明细此刻不能删的原因（例如互联 host 正在运行）；null = 可以。执行端
  /// （[deleteStorageEntry]）会再判一次，不只靠页面把按钮禁掉。
  String? blockedReasonOf(StorageEntryUsage entry) => null;

  /// [blockedReasonOf] 的结论变化时通知（页面据此重建那一行）；null = 不会变。
  Listenable? get blockStatus => null;

  /// 删除原语就是「把这些路径删掉」，没有库行 / 引用要一起处理。只有这样的所有者的
  /// 明细才允许标成 [StorageEntryDeletability.cacheBulk]（[StorageEntryUsage] 构造期
  /// 校验）：一键清缓存因此在结构上绕不过书 / 词典 / 视频各自的删除链。
  bool get deletesPlainFiles => false;

  /// 删除。只会对可删、且 [blockedReasonOf] 为 null 的明细调用。
  Future<StorageEntryDeleteOutcome> delete(StorageEntryUsage entry);
}

/// 一个类目内的单条可展开条目（一本书 / 一部词典 / 区域根下的一个子项）。
class StorageEntryUsage {
  /// [deletability] 是所有者对这一条的判定（区域只给默认值，见
  /// [StorageAreaPath.entryDeletability]）。进一键清缓存的只能是「删除 = 删路径」的
  /// 所有者的明细，违反直接抛（release 构建同样生效，不是 assert）。
  StorageEntryUsage({
    required this.id,
    required this.label,
    required this.bytes,
    required this.paths,
    required this.owner,
    required this.deletability,
    this.externalPaths = const <String>[],
    this.group,
    this.itemCount = 0,
  }) {
    if (deletability == StorageEntryDeletability.cacheBulk &&
        !owner.deletesPlainFiles) {
      throw ArgumentError(
        'storage entry $id: only plain-file owners may join bulk cache clearing',
      );
    }
  }

  /// 域内主键（EPUB 书 = bookKey，纯字幕书 = `SrtBooks.uid`，词典 = 词典名，
  /// 通用子项 = 绝对路径）。
  final String id;

  /// 无 i18n 的显示名兜底（书名 / 词典名 / `<顶层目录>/<子项名>`）。给人看的名字用
  /// [StorageEntryOwner.titleOf]。
  final String label;

  /// 所有者：删除原语与呈现。
  final StorageEntryOwner owner;

  /// 能不能删、进不进一键清缓存。存储页的「只读明细」就是
  /// [StorageEntryDeletability.no]，不另有一套编码。
  final StorageEntryDeletability deletability;

  /// 该条目占用字节数（多个目录求和）。
  final int bytes;

  /// 参与求和的绝对路径（诊断用；「删除 = 删路径」的所有者删的就是它们）。
  final List<String> paths;

  /// 「引用原文件」的外部路径：桌面导入勾了「引用原文件」时音频留在 app 目录
  /// 之外，既不占应用空间也删不掉。**不计入 [bytes]**，只用于告诉用户「这本书的音频
  /// 在别处」——否则条目显示 0 字节，用户以为音频丢了（BUG-1893）。
  final List<String> externalPaths;

  /// 明细分组名（目前只有视频：所属作品 / 合集名）。同组条目在
  /// [StorageCategoryUsage] 的明细里连续排列，UI 在组首插组头；null = 不分组。
  final String? group;

  /// 聚合条目内含的对象个数，所有者拿它翻译标题 / 判断部分失败；其余条目恒 0。
  final int itemCount;

  bool get deletable => deletability != StorageEntryDeletability.no;

  /// 控制通道的 `kind` 列。
  String get wireKind => owner.wireKindOf(this);

  /// 给人看的名字。
  String get title => owner.titleOf(this);
}

/// 所有者认领的一条：它在盘上是什么、占哪些路径。扫描器据此求和并生成明细。
class StorageClaim {
  const StorageClaim({
    required this.id,
    required this.label,
    required this.owner,
    this.paths = const <String>[],
    this.referencedPaths = const <String>[],
    this.deletability = StorageEntryDeletability.confirm,
    this.bytes,
    this.group,
    this.itemCount = 0,
  });

  final String id;
  final String label;
  final StorageEntryOwner owner;

  /// 所有者自己建的路径（解压正文、persist 目录…），无条件计入这条的体积。
  final List<String> paths;

  /// 库里**记着**的路径（音频文件、视频文件）。它可能是 app 目录里的副本，也可能是
  /// 用户「引用原文件」留在外面的原件：落在所属类目的受管根之内才计入体积，落在外面
  /// 的成为 [StorageEntryUsage.externalPaths]（不占应用空间，也不归存储页删）。
  final List<String> referencedPaths;

  /// 所有者对这一条的可删性判定。
  final StorageEntryDeletability deletability;

  /// 所有者已经量好的字节数（聚合条目：快照残留、同步数据按用途拆分）；null = 由
  /// 扫描器对路径求和。
  final int? bytes;

  final String? group;
  final int itemCount;
}

/// 根目录下的一个直接子项（扫描器列举的原始结果）。
class StorageChild {
  const StorageChild({
    required this.path,
    required this.label,
    required this.bytes,
    required this.isFile,
  });

  final String path;

  /// `<根目录名>/<子项名>`。
  final String label;

  /// 整棵子树的字节数。
  final int bytes;

  final bool isFile;
}

/// 一轮扫描的上下文：所有者枚举条目时能拿到的东西。
abstract class StorageScanContext {
  /// 内容 / 书库根。
  Directory get documents;

  /// 数据库 / 模型根。
  Directory get support;

  /// 平台的 Application Support 目录（[StorageRootId.platformSupport]）。默认数据根下
  /// 与 [support] 是同一个目录。
  Directory get platformSupport;

  /// 后台执行环境（列目录 / 求和等同步 IO 放这里跑）。
  StorageIsolateRunner get run;

  /// [root] 的直接子项（每轮扫描只列一次，所有者与扫描器共用同一份）。
  Future<List<StorageChild>> childrenOf(String root);

  /// 缓存 / 临时根的直接子项（同上，只列一次）。
  Future<List<StorageChild>> cacheChildren();
}

/// 一个存储类目里某类数据的所有者：枚举自己的条目。
///
/// 每条认领指明它的 [StorageEntryOwner]（通常就是实现方自己，或它名下按数据种类分的
/// 几个原语）。
abstract class StorageAreaOwner {
  const StorageAreaOwner();

  /// 认领的条目归哪个类目。
  StorageCategoryId get category;

  /// 这个所有者**整个**负责枚举的区域：区域里的每个文件都落在它的某条认领里（它自己
  /// 决定展开到哪一层、每条能不能删）。扫描器不再列这些区域的直接子项，也不为它们
  /// 生成「没人认领」的行。默认没有：所有者只认领自己认识的条目，剩下的由扫描器铺开。
  Set<StorageArea> get exhaustiveAreas => const <StorageArea>{};

  /// 枚举自己的条目。重活经 [StorageScanContext.run] 放后台。
  Future<List<StorageClaim>> enumerate(StorageScanContext context);
}

/// 一次存储扫描用到的全部所有者（页面与控制通道由 `StorageUsageActions.owners` 装配）。
class StorageOwners {
  const StorageOwners({required this.areaOwners, required this.files});

  /// 枚举条目的所有者。
  final List<StorageAreaOwner> areaOwners;

  /// 没有所有者认领的磁盘子项的兜底所有者（删除 = 删路径；可删与否来自区域登记）。
  final StorageEntryOwner files;

  Iterable<StorageAreaOwner> of(StorageCategoryId category) =>
      areaOwners.where((StorageAreaOwner o) => o.category == category);
}

/// 明细能不能删：所有者在条目上给的可删性（只读子项删它就是绕过护栏的裸删）。
bool isStorageEntryDeletable(StorageEntryUsage entry) => entry.deletable;

/// 删一条明细（页面与控制通道共用，确认由调用方负责）：交给它的所有者。
/// 只读明细抛 [StateError]；所有者此刻不让删（[StorageEntryOwner.blockedReasonOf]）
/// 时不执行，原因作为失败返回。
Future<StorageEntryDeleteOutcome> deleteStorageEntry(
  StorageEntryUsage entry,
) async {
  if (!entry.deletable) throw StateError('read-only entry');
  final String? blocked = entry.owner.blockedReasonOf(entry);
  if (blocked != null) {
    return StorageEntryDeleteOutcome(failure: blocked, changed: false);
  }
  return entry.owner.delete(entry);
}
