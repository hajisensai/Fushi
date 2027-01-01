## BUG-7046 · shared-dir-movies-extras-unowned
- **报告**：2027-01-01（用户：系列页一堆原盘特典，要根本性修复）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/media/video/metadata/video_source_metadata_indexer.dart` 的 `_ownerByDirectory`：一个目录里并排放着两部剧场版、特典在 `Extras/SPs/` 下时，同一层有两部作品且没有唯一的剧集作品，就判二义返回 null，20 个 Menu / PV / NCOP 一个都没绑到父作品；系列墙只隐藏已绑定的特典，于是逐个成卡。只读查用户库：未绑定的特典目录视频正好是这 20 条。
- **[x] ① 已修复** — 同一层并排几部作品时按名字证据归属（`_ownerByName`）：文件名开头相同的词最多者 → 文件名就是目录名的那部 → 名字对得上仍并列时归自然序最前者；毫无证据的不绑。共用特典不随其中一部删除（`videoWorkDeletionPlan`），删完立即改挂给留下的作品。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/metadata/video_ova_sibling_extras_test.dart`：两部剧场版、目录同名者、两部剧集各归各的、无关影片不绑、删除后改挂、两部都删才一起删。
- **备注**：旧用例「同一层两部剧集作品仍判二义」按新规则改写。已有的库在下次启动重新索引后归位。未做实机复测。
