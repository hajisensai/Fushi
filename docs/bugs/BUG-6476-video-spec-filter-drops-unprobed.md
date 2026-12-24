## BUG-6476 · 4K / HDR 筛选不再重试没得出结论的文件，大库只探到一部分
- **报告**：2026-12-25（开发者自查：#5556 拆 `home_video_page.dart` 时对照原实现发现，拆分 PR #5811 只记录未改）
- **真实性**：✅ 真 bug。
  - 控制器把「交过了」当成「不用再管」：`video_library_filter_controller.dart` 的 `_queueSpecPrime`（拆分后 351 行 `_specPrimed.addAll(batch)`）在交出去时就永久记账，页面存活期间同一路径不再交第二次。
  - 而规格服务有两种情况会让路径不带结论地离开：`video_specs_service.dart` 的 `_schedule` 在队列超过 `kVideoSpecsQueueCapacity`（256）时从栈底丢（236 行），`_probeAndStore` 遇到 `isUnavailable` 只记冷却（391 行）。两处都不通知，也没人再交。
  - 更深一层：那个会丢栈底的栈是给「滚出视口就不要了」的角标用的，筛选要的却是全库每一条，借用它必然丢。库里超过 258 个没探过的文件时，开 4K / HDR 筛选就只会出一部分。
  - 修前红：300 个文件只有 258 个得出结论（容量 256 + 并发 2）；没探成的文件被替换后也不再探（探测 1 次）。
- **[x] ① 已修复** — 规格服务加成批需求 `VideoSpecsService.openDemand()` / `VideoSpecsDemand`：交进来的路径在得出结论前一直留着，不进视口的栈，视口空了才轮到它；没探成的搁下，只由事件重新排队（冷却已过，且别的文件探出结论 / 用户又动了规格筛选；或文件被替换），没有定时器。有终局结论的不再探；后端一直不可用时每条只探一轮就停。控制器删掉 `_specPrimed`，「交过没有」问需求、「有没有结论」问 `isResolved`；关掉筛选或离开页面就撤掉没轮到的。
- **[x] ② 已加自动化测试** — `test/media/video/video_specs_service_test.dart`「BUG-6476 成批需求」组、`test/media/video/video_library_filter_controller_test.dart`「BUG-6476 每个文件都要等到结论」组（真服务 + 真文件 + 内存库）。
- **备注**：同类一并修：`packages/fushi_engine/lib/media/video/disc/disc_format.dart` 的 `DiscFormatResolver.resolve` 读盘抛出 `FileSystemException` 之外的异常时，失败的 Future 一直留在 `_inFlight`，永远没有结论、每次重筛都再抛一次；改为记日志并记成「不成盘」，测试在 `test/media/video/disc_format_test.dart`。没有动的：角标（`video_specs_badges.dart`）只管眼前这一屏，滚回来会重新 `prime`，丢栈底对它是设计内的。
