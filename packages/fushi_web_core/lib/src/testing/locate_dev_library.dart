import 'dart:io';

/// 仓库里的回归向量目录（`native/fushi_web_core/tests/vectors`）；找不到返回 null。
Directory? locateWebCoreVectors({Directory? start}) {
  Directory? dir = (start ?? Directory.current).absolute;
  while (dir != null) {
    final Directory v = Directory(
      '${dir.path}/native/fushi_web_core/tests/vectors',
    );
    if (v.existsSync()) return v;
    final Directory parent = dir.parent;
    dir = parent.path == dir.path ? null : parent;
  }
  return null;
}
