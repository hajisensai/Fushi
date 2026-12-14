## BUG-6079 · 切换配置中断后激活 ID 与实时设置错配
- **报告**：2026-12-12（反馈 lOVzheF5Cn）
- **真实性**：✅ 真 bug。基线 784cfdee42，`fushi/lib/src/profile/` 下 `profile_view_model.dart:394–405` 先单独写入激活 ID，异常时只把 ID 换回。`profile_repository.dart:351–441` 的偏好、词典先提交，Anki 最后另写，写入失败或中途退出会留下身份和实际配置错配。
- **[x] ① 已修复** — 在同一 Drift 事务中检查目标、保存实际激活配置、清回退点、切换身份和应用偏好、词典、Anki。提交成功后才发布状态。删除激活配置、启动补选也按同一事务边界写入。
- **[x] ② 已加自动化测试** — `fushi/test/profile/profile_switch_atomic_test.dart`。分别在写完身份、写完 Anki 后注入异常，验证中途另一连接的可见值、回滚后重开库的身份、偏好、词典、牌组及版本号。
