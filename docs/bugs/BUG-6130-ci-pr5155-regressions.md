## BUG-6130 · PR 5155 的 CI 在工具准备、守卫和并发读写处失败
- **报告**：2026-12-12（用户反馈 CI 失败，[主流程](https://github.com/hajisensai/Fushi/actions/runs/48942124320)、[Windows](https://github.com/hajisensai/Fushi/actions/runs/48942124262)、[FSRS](https://github.com/hajisensai/Fushi/actions/runs/48942124086)）
- **真实性**：✅ 真 bug。修复前 .github/workflows/golden-tests.yml:52 和 build-multiplatform.yml:2025 假定 Git Bash 自带 unzip，Flutter 安装器退出 127。native-cache-warm.yml:222 在 Flutter 被跳过时仍调用 Dart。native/fushi_fsrs/src/store/gen4/media.rs:425 等写命令先读快照再升写锁，竞争时绕过 SQLite 忙处理。合并前的页面和导入路径调整还遗漏了作用域、共享身份和存储接口，启动、弹窗测试仍按旧入口取代码。
- **[x] ① 已修复** — Windows 作业在获取依赖前显式提供并验证 unzip；旧版服务端源码不依赖新版 action。补丁步骤以 SDK 就绪为前置条件。媒体写事务先取得写锁，纯读保留原有快照。页面、导入及同步走现有公共接口，移除失效的豁免，测试随实际调用链验证。
- **[x] ② 已加自动化测试** — ci_toolchain_prerequisites_guard_test.dart 遍历 Windows 步骤和本仓 action；media_writes_contend_before_reading_a_snapshot 用独立持锁连接验证忙处理。补充词典重导、复习看图作用域、字幕导入与弹窗切换测试。
- **备注**：当 Windows runner 重新保证提供 unzip 或全部消费者改用其他受支持的解压方式后，可移除安装步骤并同步调整守卫。托管 runner 的实跑结果以新提交为准。
