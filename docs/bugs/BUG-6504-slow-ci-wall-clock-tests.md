## BUG-6504 · 两条测试靠机器够快才绿：慢 CI 上误红，挡住无关 PR
- **报告**：2026-12-25（#5838、#5843 的 CI）
- **真实性**：✅ 测试缺陷，产品代码没有问题。`server` 在两条 PR 上各超时一次，`package-tests (largest)` 红一次，三次都与 PR 改动无关。
- **根因**：
  - `packages/fushi_server/test/server_auto_backup_test.dart`「改计划与改别的设置同时保存」：配置改成原子写以后（`packages/fushi_server/lib/src/config/server_config_file.dart` `writeServerConfigFile`），Linux 上每次保存要另起 `ls` ×3、`cp` ×1 核对属主与权限；一条用例 12 轮、48 次保存，挤在一个 30 秒时限里。
  - `packages/fushi_engine/test/sync/fushi_screen_ocr_host_test.dart`「idle timeout never closes…」：空闲时限设成 20 毫秒走真实时钟，第二次请求解图超过 20 毫秒时，会话在识别开始前就正常到期了。
- **[x] ① 已修复**：前者每轮一条用例，先后顺序与原来相同；后者的空闲计时器改由测试拨动，并等识别真的开始再拨。没有放宽时限或断言。
- **[x] ② 已加自动化测试**：就是这两处。分别去掉产品里的写锁（`_putSchedule`）与识别前取消计时，两处都变红。
