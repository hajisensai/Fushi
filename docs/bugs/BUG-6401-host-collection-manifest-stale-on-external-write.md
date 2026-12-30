## BUG-6401 · host-collection-manifest-stale-on-external-write
- **报告**：2026-12-23（性能专项过程中发现，不是用户报告）
- **真实性**：✅ 用裸 SQL 改合集名时复现；别的进程写同一个库属于同一机制，没有单独复现。互联主机的合集清单报文体缓存只靠本连接的表写入通知作废（`packages/fushi_engine/lib/sync/host_manifest_bodies.dart:498` 的 `collectionManifestInvalidations`，装配在 `local_library_host_service/sync_state.part.dart:240`）。不经本连接的写入不发通知，主机会继续回旧清单和旧 ETag，直到本连接下一次写合集相关的表。
- **[ ] ① 未修复** — 方向：与其他清单一样按库变更戳核对（同文件的 `hostManifestStamp`）；要先解决下载进行中下载表写得很勤、每次都会让整份清单重算的问题，那正是合集单独用通知的原因。
- **[ ] ② 未加自动化测试** —
- **备注**：聚合统计与其余清单按库变更戳核对，不受影响。
- **复核**（2026-12-27，`3a5b24fa2cc`）：主机在 `sync_state.part.dart:239–242` 为合集装配两条表通知。`host_manifest_bodies.dart:442,461–465` 预先登记这份缓存，后续 `putIfAbsent` 不会再为它补上库变更戳。因此外部写入后仍可能返回旧清单。
