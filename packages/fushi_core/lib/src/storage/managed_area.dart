/// 受管文件账本（第 3 批 D3，设计 §3.2）认的「区域」：宿主区域登记表（引擎
/// `StorageAreaRegistry`）在 fushi_core 里的投影。
///
/// 账本只记 Fushi 自己放进受管根（[kManagedFileRoots]）里某个区域的文件：判「这条
/// `fushi-root://` 值是不是自家文件」只看它落在哪个区域里（最长 `relativePath` 前缀），
/// 不再按目录前缀、软链、规范化后的绝对路径去猜。区域登记表本身在引擎 / app / 服务端
/// （D1），fushi_core 看不到它，所以由宿主在登记根表时一并给出（`StorageRootTable
/// .managedAreas`），迁移段与运行期账本用的是同一份。
library;

import 'package:fushi_failures/fushi_failures.dart' show ContractError;

import 'storage_root_id.dart';

/// 账本只记这几个根下的文件（设计 §3.2「回填」：`documents` / `support` /
/// `androidAltDocuments`）。缓存根整根可清、`userExports` / `downloads` 是用户自己的
/// 东西、`hostData` 是服务端控制面，都不归账本回收。
const Set<StorageRootId> kManagedFileRoots = <StorageRootId>{
  StorageRootId.documents,
  StorageRootId.support,
  StorageRootId.androidAltDocuments,
};

/// 一个受管区域：[root] 下的 [relativePath]（`/` 分隔、不以 `/` 开头或结尾），id 即
/// `StorageArea.id`。
final class ManagedArea {
  /// 见字段。
  const ManagedArea(this.id, this.root, this.relativePath);

  /// `StorageArea.id`（`managed_files.area_id` 的落库值）。
  final String id;

  /// 区域所在的根。
  final StorageRootId root;

  /// 根下相对路径。
  final String relativePath;

  /// [rel] 是否**严格**落在本区域里（等于区域本身不算：账本永远不登记整个区域目录，
  /// 否则一次回收就是删整个区域）。
  bool contains(String rel) =>
      rel.length > relativePath.length + 1 &&
      rel.startsWith(relativePath) &&
      rel.codeUnitAt(relativePath.length) == 0x2f;

  @override
  bool operator ==(Object other) =>
      other is ManagedArea &&
      other.id == id &&
      other.root == root &&
      other.relativePath == relativePath;

  @override
  int get hashCode => Object.hash(id, root, relativePath);

  @override
  String toString() => 'ManagedArea($id, ${root.name}/$relativePath)';
}

/// 宿主的受管区域表（按根分组、最长前缀优先）。
final class ManagedAreaTable {
  /// [areas] 的 id 不得重复。
  ManagedAreaTable(Iterable<ManagedArea> areas)
    : areas = List<ManagedArea>.unmodifiable(areas) {
    final Set<String> ids = <String>{};
    for (final ManagedArea area in this.areas) {
      if (!ids.add(area.id)) {
        throw ContractError.value(area.id, 'areas', 'duplicate area id');
      }
    }
  }

  /// 没有任何区域（不登记账本的场合：内存测试库、备份包内库）。
  static final ManagedAreaTable none = ManagedAreaTable(const <ManagedArea>[]);

  /// 全部区域。
  final List<ManagedArea> areas;

  late final Map<StorageRootId, List<ManagedArea>> _byRoot = () {
    final Map<StorageRootId, List<ManagedArea>> out =
        <StorageRootId, List<ManagedArea>>{};
    for (final ManagedArea area in areas) {
      (out[area.root] ??= <ManagedArea>[]).add(area);
    }
    for (final List<ManagedArea> list in out.values) {
      list.sort(
        (ManagedArea a, ManagedArea b) =>
            b.relativePath.length.compareTo(a.relativePath.length),
      );
    }
    return out;
  }();

  /// id → 区域。
  late final Map<String, ManagedArea> byId = <String, ManagedArea>{
    for (final ManagedArea area in areas) area.id: area,
  };

  /// [root] 下 [rel] 落在哪个区域（最长前缀）；不在受管根、不在任何区域里为 null。
  ///
  /// `androidAltDocuments`（Android 落选的书库候选根）与 `documents` 同布局：按
  /// `documents` 的区域认。
  ManagedArea? areaOf(StorageRootId root, String rel) {
    if (!kManagedFileRoots.contains(root)) return null;
    final StorageRootId layout = root == StorageRootId.androidAltDocuments
        ? StorageRootId.documents
        : root;
    for (final ManagedArea area in _byRoot[layout] ?? const <ManagedArea>[]) {
      if (area.contains(rel)) return area;
    }
    return null;
  }
}
