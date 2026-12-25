## BUG-6783 · 全屏歌词动画里查词弹窗开着时点空白，会查到停在屏外的歌词页上的字
- **报告**：2026-12-25（用户：「怎么点空白也会出查词」，附群唱样式截图）
- **真实性**：✅ 真 bug。查词弹窗开着时整屏盖着遮罩，点按走 `fushi/lib/src/pages/implementations/reader_fushi_page.dart` 的 `onDismissBarrierTap`：它把落点换算到 `_surfaceWebViewKey`、再经 `_surfaceController` 让页面按坐标取词。这两个取的是「歌词模式 → 歌词 WebView」，没算上全屏歌词动画：动画开着时歌词 WebView 停在屏外、仍有尺寸，于是按同一坐标选中了那张看不见的页面上的字，点空白也弹出无关的词，点气泡里的字查到的也是别的词。Shift 悬停走同一出口，同样受影响。弹窗没开时点空白不受影响（动画自己按字框判）。
- **[x] ① 已修复** — 动画在场时 `_surfaceController` 为 null（没有可交互文档），取词 / 悬停 / 高亮 / 清选区都不再碰屏外的页面；弹窗外的点按经 `LyricVisualizerLookupLink` 交给动画自己判：点中字换词，空白关弹窗。
- **[x] ② 已加自动化测试** — `cappella_visualizer_test.dart`「点头像看大图、点字查词；点气泡空白留给宿主」（转交落点：字 / 空白 / 头像 / 卸载后）、`reader_dismiss_barrier_tap_test.dart`（阅读器接线守卫）。
- **备注**：没有在真实窗口里复测原始路径。音乐歌词页没有歌词 WebView，点弹窗外只关弹窗，不受影响。
