## BUG-5626 · 卡面里模板脚本合成的 `a.click()` 不经用户操作就打开外链 / 跳来源 / 查词
- **报告**：2026-11-28（#4662 审查中发现）
- **真实性**：✅ 真 bug。卡片模板脚本在显示时 `document.querySelector('a[href^="https"]').click()`，页内链接脚本照样把它当点击交给宿主，系统浏览器被拉起；`location = 'fushi://source…'` 在 Android 上也会直接跳来源。根因：
  - `fushi/lib/src/pages/implementations/srs/srs_card_face.dart:675` 起 `kSrsCardLinkScript` 的捕获监听不区分真实点按与合成点击；
  - `fushi/lib/src/pages/implementations/srs/srs_card_face.dart:855` 点图放大同样；
  - `fushi/lib/src/pages/implementations/srs/srs_card_face.dart:888` 导航策略里的 `fushi://` 兜底不看手势。
- **[x] ① 已修复** — 新增外壳判据 `fushi/lib/src/srs/srs_card_user_activation.dart`（`window.__fushiSrsUserActivated(e)`：可信事件、可信派发之中，或浏览器瞬时用户激活 `navigator.userActivation.isActive`），装在外壳 `<head>` 最前面，原生 getter 装时取下并绑死、判据以不可写不可重配置属性挂上，模板脚本改 `navigator.userActivation` / 覆盖判据都无效。链接脚本照旧拦下所有默认导航，但只有用户激活下才开外链、跳来源、查词；点图放大同样；导航策略的 `fushi://` 兜底只在平台报了用户手势（`hasGesture == true`）时才交宿主。#4662 的页内 `#锚点` → `location.hash` 接管不变。同一次真实点按里模板转手的合成点击（点按钮 → 脚本 `link.click()`）照常生效。
- **[x] ② 已加自动化测试** — `fushi/test/srs/srs_card_face_shell_test.dart`：合成点击只拦导航不交宿主、锚点照跳；同一次派发里转手放行、派发结束后不放行、瞬时激活放行、合成 pointerdown 不开门；篡改 userActivation / 覆盖判据无效。`fushi/test/srs/srs_card_lookup_test.dart`：无手势的 `fushi://` 导航只取消。
- **备注**：同 BUG-5625 的局限——直接 `callHandler('onSrsCardLink', …)` 绕过事件的脚本这里堵不住，需要宿主侧不可伪造的信号；iOS / macOS 插件不给导航手势（`hasGesture` 为 null），`fushi://` 兜底在那两端只取消（用户点的来源链接本来就由链接脚本接走）。Windows 卡面不开导航拦截（`useShouldOverrideUrlLoading: false`），脚本 `location = 'https://…'` 仍会把卡面整页带走、由外壳重载兜底（不会打开外部浏览器）。
