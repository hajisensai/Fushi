## BUG-5698 · 云通道标签三份载体双写双读，旧载体待退役
- **报告**：2026-12-01（用户：架构重构 B2 复审，PR #4737「cloud-tags 云盘通道同步标签：做」）
- **真实性**：✅ 真（兼容层登记，不是行为错误）。拍板 cloud-tags 之后，云通道上同一套标签 LWW
  知识有三份载体，长期双写双读：
  1. 新载体：`__collections__/tags-<deviceId>.json`（清单内核 `fushi/lib/src/sync/sync_orchestrator/manifest_sync.part.dart`，
     种类描述 `packages/fushi_engine/lib/sync/kinds/manifest_kind.dart` 的 `TagsManifestKind`）；
  2. 旧载体 A：书文件夹里的标签 sidecar `tags.json`（`kSyncBookTagsAssetName`，写
     `fushi/lib/src/sync/sync_manager.dart:1496-1500`，读 / 合并 `fushi/lib/src/sync/sync_orchestrator.dart:2628-2650`、
     解析 `parseTagSidecar` `sync_orchestrator.dart:2803`）——只覆盖书，cloud-tags 之前的版本只认它；
  3. 旧载体 B：云视频目录清单条目上的标签时钟（`fushi/lib/src/sync/video_manifest.dart`、
     `fushi/lib/src/sync/cloud_remote_video_client.dart`）——只覆盖视频，cloud-tags 之前的版本只认它。
  三份并入都是同一套 LWW-element-set，幂等、不冲突，所以现在不是错误结果；代价是每本书 / 每个视频
  多一份标签写读，且「标签走哪条路」有三个真相源。
- **[ ] ① 未修复** — 退役计划（随架构重构第 3 批单次迁移，或另行拍板）：
  - **影响范围**：cloud-tags（PR #4737）之前的 app 版本，在云盘通道上只从旧载体 A / B 读写标签；
    这些版本看不到合集 / 游戏 / 字幕书的标签（只有新载体有），书 / 视频的标签靠旧载体与新版互通。
  - **清理条件**：不再支持 cloud-tags 之前的版本作为同一云盘的对端（以最低兼容版本号门槛为准，
    由用户拍板何时抬）。
  - **要删的代码**：`sync_manager.dart` 写 `tags.json` sidecar 的分支与 `kSyncBookTagsAssetName`
    常量的写用途；`sync_orchestrator.dart` 读 sidecar 并入标签的函数与 `parseTagSidecar`；云视频清单
    条目上标签时钟的写读（`video_manifest.dart` / `cloud_remote_video_client.dart` 里 tag 字段）。
    远端已存在的 `tags.json` 不需要迁移（新载体已含同一份知识），只停写停读；存量键名 / 文件名不改。
- **[ ] ② 未加自动化测试** — 退役时补：两台新版设备只经 `tags-<deviceId>.json` 互通书 / 视频标签、
  不再产生 sidecar 写入（`fushi/test/sync/manifest_sync_kernel_test.dart` 的云通道标签组扩展）。
- **备注**：`docs/agent/subsystem-map.md` 清单类内核段与 `packages/fushi_engine/lib/sync/kinds/sync_kind.dart`
  标签种类注释指向本条。
