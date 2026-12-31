## BUG-6985 · AI / 命令行清空收藏句会连上锁作品的一起删掉
- **报告**：2026-12-31（合并 #6050 时发现；拍板 design-ctl-fav-clear-locked，用户选「跳过上锁作品」）
- **真实性**：✅ 真 bug。`fushi/lib/src/ops/ctl_library_shelf.dart` 的 `clearFavorites` 直接整表清空，返回的条数也算上锁作品的收藏句；同一组操作里列出、导出、按 id 删都已经把上锁作品当作不存在。
- **[x] ① 已修复** — 清空改为只删列得出的那些，逐条写删除墓碑，整批在一个事务里。
- **[x] ② 已加自动化测试** — `fushi/test/ops/ctl_media_lock_ops_test.dart`「清空收藏句」：上锁的留着、不计数，解锁后才清得掉。
- **备注**：app 里收藏夹自己的「清空」不经过这里，行为不变。
