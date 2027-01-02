/// NFO 文件名判据（来源扫描的清单与 NFO 读取共用一份）。
library;

/// [path] 的扩展名是不是 `.nfo`（不分大小写）。
bool isNfoPath(String path) =>
    path.length >= 4 && path.substring(path.length - 4).toLowerCase() == '.nfo';
