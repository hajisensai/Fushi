/// 「浏览」模块里在线来源的三节（Mihon 的 Browse 形态：Sources / Extensions，
/// 扩展仓库挂在扩展页的工具栏上）。
enum OnlineSourcesSection {
  /// 已装扩展提供的在线源：点进源的浏览页（热门 / 最新 / 搜索）。
  sources,

  /// 可装扩展目录 + 已装扩展的启停 / 卸载 / 更新。
  extensions,

  /// 扩展仓库（添加 / 改地址 / 删除 / 刷新）。
  stores,
}
