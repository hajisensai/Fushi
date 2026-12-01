## BUG-5663 · 系统开了「减弱动态效果」，首页更新横幅等 23 处动画照样播放
- **报告**：2026-12-01（架构审计 ui-design-system / motion-gating-two-helpers 核验时发现）
- **真实性**：✅ 真 bug。`fushi/lib/src/pages/implementations/updates_dashboard_banner.dart:91`
  的注释写「减弱动态效果 / 墨水屏下零时长」，94-99 行实际调用的却是只看墨水屏的
  `einkSafeDuration`（`fushi/lib/src/utils/adaptive/adaptive_platform.dart:184`），系统开启
  减弱动态效果时尺寸 / 淡入淡出动画照样播。根因是归零判据有两套：`einkSafeDuration`
  （只看 eink）与 `fushiMotionDuration`（eink + `MediaQuery.disableAnimations`），名字都像
  正确答案，调用点随手挑一个；另外还有 `fushiExpressiveMotionEnabled`（与 `fushiMotionEnabled`
  逐字重复）、`fushi_expressive_progress.dart` 的 `_motionAllowed`（不看 eink）和十余处直接读
  `MediaQuery.maybeDisableAnimationsOf` 的手写判据。同类实例：`einkSafeDuration` 的 23 处调用
  （视频控制条、浏览页标签切换、设置共享组件、玻璃组件等）全部不看减弱动态效果。
- **[x] ① 已修复** — 按类收口成单一判据：删 `einkSafeDuration`、`fushiExpressiveMotionEnabled`、
  `_motionAllowed`，全部调用改走 `fushi_motion_tokens.dart` 的 `fushiMotionEnabled` /
  `fushiMotionDuration`；直接读 `maybeDisableAnimationsOf` 的组件改用 `fushiMotionEnabled`
  （唯一豁免是 context 之外生成 WebView 注入样式的 `popup_settings_injection.dart`）。
  动画实参里的裸 `Duration(` 字面量一并换成 `FushiMotion.*` / `Durations.*` token 或带文档的具名
  常量，ungated 的补间包上 `fushiMotionDuration`。
- **[x] ② 已加自动化测试** — `fushi/test/updates/updates_dashboard_banner_test.dart`「减弱动态效果
  下横幅动画零时长」：`MediaQuery(disableAnimations: true)` 下横幅的 `AnimatedSize` /
  `AnimatedSwitcher` 时长必须是 0（旧实现 220ms / 180ms 会红）。按类守卫在
  `fushi/test/build/motion_type_token_guard_test.dart`：已删 helper 不许回潮、lib/ 里除 token 源外
  不许直接读减弱动态效果开关、动画时长实参不许写裸 `Duration(` 字面量。
- **备注**：用户可见变化——系统开「减弱动态效果」后，这 23 处原先照播的动画改为瞬时；墨水屏主题下
  鼠标滚轮平滑滚动（`smooth_wheel_scroll.dart`）改为直接跳转（原先只看减弱动态效果）。
- **返修（PR #4719 复审）**：首轮只收了 `einkSafeDuration` 那 23 处，直接吃 `FushiMotion.*` /
  `Durations.*` token、或手写 `motion ? Duration(…) : Duration.zero` 的动画实参仍未门控（如
  `fushi_m3e_player.dart` 的 AnimatedScale、`lyrics_player_md3.dart` 悬停倾斜、`library_filter_dropdown.dart`、
  查词弹窗入场淡入只看墨水屏、`FushiExpansionTile` 展开动画完全不看）。改为结构约束：守卫
  「lib/ 动画时长实参一律经 fushiMotionDuration 门控」扫 Animated* / TweenAnimationBuilder /
  滚动动画 / 路由转场的时长实参（顺着同文件常量与局部变量追一层），AnimationController 逐文件登记
  运行门控；`MediaQuery.disableAnimationsOf` 与 `accessibilityFeatures.*` 的直读也纳入单一判据规则
  （`reader_fushi/lyrics.part.dart` 收编）。
