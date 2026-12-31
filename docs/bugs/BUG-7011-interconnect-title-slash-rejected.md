## BUG-7011 · 书名里有斜杠就传不上互联主机
- **报告**：2026-12-12（GitHub #5162 / 反馈 39Tv_85pG7；拍板台 39Tv_85pG7「你定」，2026-12-30：「根本性做完，名字和地址解耦」）
- **真实性**：✅ 真 bug。客户端把书名 `Uri.encodeComponent` 后当路径段发；服务端 `packages/fushi_engine/lib/sync/fushi_sync_server.dart` 的 `canonicalRequestPath` 先把整条路径 `decodeFull`，名字里的斜杠与路径分隔符混在一起，被 `fushi_sync_server/library.part.dart` 的 `_rejectUnsafeAssetId` 判成 403。同一道闸门用 `contains('..')` 判穿越，`Wait... What` 这类连点书名、视频 id 也一起被拒。
- **[x] ① 已修复** — 名字与地址分开，唯一实现 `packages/fushi_engine/lib/sync/library_item_address.dart`：名字能当一个路径段的，地址与旧版本逐字节相同；不能的用不透明标识 `~id1.<base64url>`，发之前看 host 的能力位 `liveLibrary.opaqueItemAddress`。host 在解码前把老 client 发来的 `%2F` 换成同一种标识，所以只升级 host 也能收下。穿越判断收成 `_isTraversalId` 一份，按 `..` 段判。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/sync/library_item_address_test.dart`、`fushi/test/sync/fushi_client_live_book_test.dart`（真 client × 真 host 的上传 / 下载 / 封面 / 删除、老 client、老 host）、`fushi/test/sync/library_item_address_guard_test.dart`
- **备注**：同类盘点。音频库显示名（互联推送的路径段、云端资产文件名）一起修；漫画 / 有声书 / 视频 / 章级进度的键是清洗过的 bookKey / uid，词典名由原生导入器清洗，不含分隔符，只统一到同一个编码入口；音乐、助手、下载、订阅、任务端点的 id 是机器生成的，不带标题。新 client 对老 host：仍被 403，对端升级后可传。含 `..` 段（`../x`）的名字仍拒。
