## BUG-5720 · 老 host 学到 hostId 后复习库互联绑定 / 位置键成孤儿
- **报告**：2026-12-01（批 3 B5 HostIdentity 收口时盘点出的残留，不是用户报的）
- **真实性**：✅ 真 bug。从代码路径推出，没有在真机上复现。
  - 复习库同步目录的身份是 `interconnect:<HostIdentity.key>`（`fushi/lib/src/srs/srs_directory_key.dart:67`），经 `InterconnectSyncBackend.connectedHostIdentity` 取得。
  - 老 host 学到 hostId 后，目录键从地址伪 id 变成 hostId。
  - 复习库的位置和绑定（`via` 目录键）存在 SRS store 里，不在配对列表所在的那个 Drift 库事务内，配对列表的键归并（`fushi/lib/src/sync/host_keyed_state.dart` 的 `mergeHostKeyedState`）够不到。
  - 已在登记表 `kHostKeyedStates` 里登记为 `pending` 项 `srsSyncDirectory`（登记守卫 `host_keyed_state_registry_guard_test.dart` 认它），其余合并型状态已随 BUG-5718 / 5719 修好。
  - **范围（批 3 B5 复审收窄）**：本 bug 只剩 Rust SRS store 那半（`sync2_locations` 里的位置与 `via` 绑定）。同一位置身份在 app 库里按它记账的两条设备本地偏好——关掉的位置 `srs_sync2_disabled_locations`、端到端加密密钥 `srs_sync2_location_keys`——与配对列表同库，已登记为合并型 `srsLocationPrefs`，在配对写口 / 启动归并的同一事务里把 `interconnect:<旧键>`（及 `obfuscated:` 前缀版）改成规范键（`host_keyed_state.dart` 的 `_mergeSrsLocationPrefs`）。之前漏了它们：用户关掉的位置换键后会静默重新开启、开了加密的位置换键后每轮报「需要口令」。待忘清单 `srs_sync2_forget_pending` 只记文件夹位置（`folder:<id>`），不涉及。登记守卫现在也把派生键构造函数 `srsInterconnectDirectoryKey(` / `srsInterconnectLocationIds(` 算作用到 host 键。
  - 结果：被当成换了同步目录。
  - **升级当下就会触发一次，不只是将来「学到 hostId」那一刻**（批 3 B5 复审补记）：B5 之前目录键取「所连那条地址的 URL」，B5 之后取 [`HostIdentity.key`](../../packages/fushi_engine/lib/sync/host_identity.dart)。升级到 v183 的第一次复习同步，下面两类用户的目录键当场就变，复习库当成「加入新目录」重新上传一遍（不丢数据，但会整库重传、旧目录的位置 / 绑定成孤儿）：
    1. 复习同步走的是一条**没有 hostId 的老地址**，而同一份配对凭据（或同一证书指纹）下另有一行带 hostId——老地址被认领，键从它的 URL 变成那台的 hostId；
    2. 同一份配对凭据下有**多条没有 hostId 的老地址**（手输的局域网 + DDNS 之类），会话选中的那条不是地址伪 id 字典序最小的那条——键从它自己的 URL 变成最小那条的 URL。
    - 只配了一条老地址、或复习同步本来就落在带 hostId 的行上的用户不受影响。
- **[x] ① 已修复**（2026-12-12，拍板 kV5EPlNjeT 方案 A）。当前运行库是 Gen4，协议 3 的 `sync2_locations` 是封存的迁移源。新增整库命令 `location_rename`（`native/fushi_fsrs/src/store/gen4/cmd/sync/rename.rs`），在一次本地写事务内按精确位置键迁移各集合的 `collections.via`、位置标记与加密记忆、每台设备的 head、转发与旧根记账、媒体状态，以及 `gen4_out` 上传水位和 `gen4_hrt` 承袭指纹（含每个密钥指纹对应的进度）。同名碰撞保留较新记录，重放幂等。没有改动封存库或远端文件。
  - `fushi/lib/src/sync/host_keyed_state.dart` 将 `srsSyncDirectory` 登记为提交后执行。配对写口与启动归并都把同一批 `HostKeyMerge` 派生的明文、混淆两套位置交给已绑定的主进程复习库。认领旧地址时沿用 v185 行标记，复习库成功后才按现读配对清除，避免失败或并发编辑丢掉认领依据。
- **[x] ② 已加自动化测试**。`fushi/test/sync/host_keyed_state_test.dart` 覆盖配对主库回滚不调用、写入口认领、混淆目录、失败后启动重放。Rust `location_rename` 定向测试覆盖经 C ABI 跨 profile 搬绑定、媒体、同前缀目录隔离、加密与普通水位碰撞、记录合并和重放。
- **备注**：与 BUG-5718、BUG-5719 是同一个机制。
