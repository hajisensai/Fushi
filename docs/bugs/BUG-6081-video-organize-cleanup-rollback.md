## BUG-6081 · 视频整理提交后旧目录清理失败误触磁盘回滚
- **报告**：2026-12-12（反馈 3zMlMsuOSo，代码审查）
- **真实性**：✅ 真 bug，静态定位。packages/fushi_engine/lib/media/video/organize/video_filename_organize_service.dart:656-687（修复前）将已提交的库事务与清空旧目录置于同一回滚范围，目录枚举失败只会回滚磁盘。
- **[x] ① 已修复** — 将提交后的清理移出回滚范围，检查存在性、枚举和删除的文件系统错误均单独记录。保持已提交的路径及撤销计划。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/video/organize/video_filename_organize_test.dart` 注入旧目录枚举异常，核对新文件、库路径、撤销后原文件和原路径。
