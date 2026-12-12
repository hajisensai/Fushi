## BUG-6026 · 截屏识字定格帧跨线程回收，选取层 onDraw 画到已回收位图 SIGABRT
- **报告**：2026-12-10（应用内反馈 v0de7i39_3 / J3eTuO_fTi / IeECC-5k_S / fugnhirKuO 崩溃簇，libhwui「cannot access an invalid/free'd bitmap」SIGABRT）
- **真实性**：✅ 真 bug。根因：`fushi/android/app/src/main/java/app/fushi/reader/ScreenOcrService.java` 的 `releaseFrame`（develop 上为 `cardWriter.execute(frame::recycle)`）在 cardWriter 线程直接回收定格帧；`removeSelectionView` 用异步 `windowManager.removeView`（只排 MSG_DIE），排在它前面的重绘仍走 `SelectionView.onDraw`。onDraw 的 `isRecycled()` 检查与回收不在同一线程，是 TOCTOU：检查通过后另一线程回收，`Canvas.drawBitmap` 的 JNI 访问已释放的位图包装即 abort。
- **[x] ①** 修复（PR #5067）：回收仍排在卡图写盘之后（同一条单线程队列），写完转 `mainHandler.post` 在主线程回收；`removeSelectionView` 改 `removeViewImmediate`。回收与 onDraw 同线程，TOCTOU 不再成立。
- **[x] ②** 源码守卫 `fushi/test/floating_ball/screen_ocr_session_and_card_image_guard_test.dart`：钉住同步摘除、主线程回收、所有 `releaseFrame` 调用点先拆层；扫 `app/fushi/reader` 下 Java：自绘位图又回收位图的悬浮层禁止异步 `removeView`。
- **备注**（审查 PR #5067 时登记的非阻塞项）：
  - 未在真机复测原始失败路径（点字 / 点空白关闭选取层瞬间的重绘）；崩溃是竞态，需真机连续多次截屏识字 → 立即关闭验证无 SIGABRT。
  - 同类守卫是「整文件含 `onDraw(` + `drawBitmap(` + 回收 + `.removeView(`」的子串启发式，只列 `java/app/fushi/reader` 一层，不进子包、不扫 `kotlin/`。更结构化的收口是把「悬浮层持有的位图」收成一个所有者类型（主线程引用计数 / 只在主线程释放），让跨线程 recycle 写不出来；当前全仓只有 ScreenOcrService 一处画 + 回收位图（FloatingBallService 只画不回收，AppWindowSnapshot / SystemOcrChannel 的位图不上 View），暂不值得为此建类型。
