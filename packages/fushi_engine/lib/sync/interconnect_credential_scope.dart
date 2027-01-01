/// 一枚互联凭据能到哪些端点。**默认拒绝**：签给浏览器扩展的凭据只到 [kBrowserExtensionEndpoints] 里逐条写明的
/// 路径，其余（WebDAV 文件树、库、同步、复习同步、助手、远程更新……以及以后新增的任何路由）一律 403
/// `credential_scope`。判定只在 `interconnect_module.dart` 认人那一步做一次，路由与 handler 都不参与。
library;

/// 浏览器扩展（`tools/browser-extension/`）带凭据请求的全部端点，逐条精确匹配（不收子树、不收前缀）。
/// 本 host 没有的那些（app 专有）也在内：扩展问到时应得到 404「没有这个功能」，而不是 403。
///
/// 守卫 `browser_extension_endpoints_guard_test.dart` 从扩展源码里抽出它真正请求的路径与这里逐条比对。
const Set<String> kBrowserExtensionEndpoints = <String>{
  '/api/anki/matches',
  '/api/anki/note/open',
  '/api/anki/open',
  '/api/anki/overwrite',
  '/api/anki/overwrite/undo',
  '/api/duplicate',
  '/api/extension/favorite',
  '/api/extension/fonts',
  '/api/extension/fonts/dictionary',
  '/api/extension/fonts/download',
  '/api/extension/fonts/file',
  '/api/extension/popup-settings',
  '/api/extension/popup-size',
  '/api/extension/profiles',
  '/api/extension/site-cookies',
  '/api/extension/status',
  '/api/extension/study',
  '/api/extension/video-favorite',
  '/api/lookup/audio',
  '/api/lookup/audio/list',
  '/api/lookup/dictionary',
  '/api/lookup/lemmas',
  '/api/media/dictionary',
  '/api/mine',
  '/api/mine/preview',
  '/api/ocr/image',
  '/api/srs/open',
  '/api/srs/term-status',
  '/api/srs/term-status-batch',
  '/api/subtitle/align',
  '/api/subtitle/fetch',
  '/api/subtitle/parse',
  '/api/subtitle/search',
  '/api/youtube/captions',
};

/// 一枚凭据的作用域。
enum InterconnectCredentialScope {
  /// 共享口令、已配对设备与 `legacy-` 设备：作用域不设限（更细的信任级由路由的门判）。
  full,

  /// 签给浏览器扩展的凭据。
  browserExtension;

  /// 这枚凭据能不能到 [path]（规范化路径）。
  bool covers(String path) => switch (this) {
    InterconnectCredentialScope.full => true,
    InterconnectCredentialScope.browserExtension =>
      kBrowserExtensionEndpoints.contains(path),
  };
}
