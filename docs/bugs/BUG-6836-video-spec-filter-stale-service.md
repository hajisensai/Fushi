## BUG-6836 · 开着 4K / HDR 筛选时换库，仍订阅旧的规格服务
- **报告**：2026-12-25（开发者自查：#5556 拆 `home_video_page.dart` 时对照原实现发现，拆分 PR #5811 只记录未改）
- **真实性**：✅ 机制属实。`videoSpecsProvider` 换库后会交出新的服务实例，但 `video_library_filter_controller.dart` 的 `_syncSpecsSubscription`（拆分后 356 行）只在用户改规格筛选 / 清空时才比对实例，平时判定用的是现取的新实例、收通知的却还是旧实例：新服务探出结论后没有人通知重筛。卡片角标同一机制：`home_video_page.dart` 12948 行 `ref.read(videoSpecsProvider)`，页面不重建就一直拿着旧实例。
  - 触发面：现有的换库流程（恢复备份、迁移数据目录、重试开库）都会让根视图先离开首页或重启 app，视频库页会跟着重建，所以目前没有找到用户能直接碰到的路径；它是「页面活过一次换库」时必现的缺陷。
  - 修前红：换服务后新服务得出结论，控制器 0 次通知；页面级测试里换服务后旧结论的卡片仍在、角标不变。
- **[x] ① 已修复** — 控制器不再自己取服务，改为跟随（`followSpecs`，页面接 `ref.listenManual(videoSpecsProvider, …)`）：判定、交批、订阅、需求用同一个实例，实例一换就退旧订新、撤旧需求并重筛。角标改在 `Consumer` 里 `ref.watch`。
- **[x] ② 已加自动化测试** — `test/pages/home_video_disc_spec_test.dart` 两条「BUG-6836」（真页面换 provider）、`test/media/video/video_library_filter_controller_test.dart`「规格服务订阅」组。
- **备注**：换库后仍持旧实例的其他地方：`home_video_page.dart` 打开 `VideoWorkDetailPage` 的两处在推路由时把 `videoSpecs` 与 `database` 一起按值传进去，作品详情页与合集详情页整页都绑在那一代库上，不只是规格服务；单换规格服务没有意义，这里没改。
