import 'dart:io';

import 'package:fushi_core/fushi_core.dart';

/// 合集自有磁盘资产（`video_covers/collections/<id>.jpg` 封面、v68 附加图）。
///
/// 回收不在这里：`media_collections.cover_path` 与 `media_images.path` 带受管文件账本
/// 声明（第 3 批 D3），删合集（任何一条删除路径，含同步删除传播、合并解散、外键级联删
/// 附加图行）与清空自有封面都由库触发器释放引用，引用数归零的文件由唯一回收器
/// `ManagedFileKeeper` 删——别的合集 / 视频还借用着同一张图时引用数不为零，自然保留。
/// 以前「删合集」要经专门的包装函数先快照行、删行、再按目录护栏删文件，漏调一个入口就
/// 永久泄漏（BUG-1319）；现在直接调 `FushiDatabase.deleteMediaCollection` /
/// `updateMediaCollectionCoverPath(id, null)` 即可。

/// 按身份快照还原一个被删掉的合集之后（整理撤销，BUG-5461），把指向已不存在文件的
/// 自有资产引用清掉：自有封面 `coverPath` 置 null（回落成员借用链）、文件已不在的
/// 附加图行删掉（重刮即回填）。删合集时这些文件已进回收；移空自删的文件还在——还原时
/// 按文件在不在取舍，不另记是哪条删除路径。
Future<void> dropMissingCollectionAssetRefs(
  FushiDatabase db,
  int collectionId,
) async {
  final MediaCollectionRow? row = await db.getMediaCollectionById(collectionId);
  if (row == null) return;
  final String? coverPath = rootRegistry.tryResolveNullable(row.coverPath);
  if (coverPath != null &&
      coverPath.isNotEmpty &&
      !File(coverPath).existsSync()) {
    await db.updateMediaCollectionCoverPath(collectionId, null);
  }
  final List<int> missing = <int>[
    for (final MediaImageRow image in await db.getMediaImagesForCollection(
      collectionId,
    ))
      if (!File(rootRegistry.localPathOrEmpty(image.path)).existsSync())
        image.id,
  ];
  if (missing.isEmpty) return;
  await (db.delete(
    db.mediaImages,
  )..where(($MediaImagesTable t) => t.id.isIn(missing))).go();
}
