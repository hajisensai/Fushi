# Discord 动态（Rich Presence）—— 设计与拍板

提案页（含 mockup、调研来源）：用户 2026-11-28 拍板 D1–D8 全按建议。本文件是实现的唯一依据。

## 拍板结论

| # | 结论 |
|---|---|
| D1 | 桌面端（Windows / macOS / Linux）**默认开**；第一次真的发出状态时弹一次性提示（「关闭」/「设置」），更新上来的老用户也会看到 |
| D2 | 作品被拦（私密 / 上锁 / NSFW）时**清空**状态，不退回「Using Fushi」之类的泛化文案 |
| D3 | 默认「标题和进度」+ 显示封面（只用刮削来的远程封面 URL，本地封面绝不上传） |
| D4 | 有声书（srt_books）与音乐专辑补上「私密」一级（之前只有公开 / 上锁） |
| D5 | Android 先做 Social SDK 探针再上，iOS 以后做且默认关（要 Discord 登录）。**本期只做桌面** |
| D6 | 状态上不放按钮 |
| D7 | 复习闪卡默认分享，只显示牌组语言与剩余张数，不显示连胜 / 保持率 |
| D8 | 「状态里的名字」三选一：Fushi（默认）/ 作品标题 / 都不显示；Discord 动词（Playing / Watching / Listening to）由类型决定，阅读只能是 Playing |

## 硬规则（不是设置项）

- 私密 / 上锁（含本次会话已解锁）/ NSFW 的作品，直接标或经合集 / 隐私来源继承的，**一律不发**，并立刻清空 Fushi 的状态。
  判定只走 `fushi/lib/src/presence/presence_privacy.dart` 一处，读 `MediaPrivacySnapshot` / `MediaLockSnapshot` /
  `MediaNsfwSnapshot`（+ 游戏 `GalgameEntry.isNsfw`），宁可多藏。
- 浏览器（含无痕）不是动态来源。
- 不发本地路径、文件名、库名、本地封面。封面只用 http(s) 的刮削 URL。
- 清空不受节流限制（立刻发）。

## 结构

```
各页面 / 会话 ──open/update/close──▶ PresenceHub（fushi/lib/src/presence/presence_hub.dart）
StudyClock.touch/start ──静态 activitySink──▶ PresenceHub.touchStudy（空闲判定）
PresenceHub.current ─┐
设置 / 三个隐私快照 ──┼─▶ DiscordPresenceController（判定 + 组 payload）
                     └─▶ FfcPresenceClient（packages/fushi_compute，Rust `native/fushi_compute/src/presence.rs`）
                              └─▶ Discord 本地 IPC（Windows 命名管道 / Unix socket）
```

- **为什么放进 fushi_compute 而不是新 crate**：新 crate 要动原生登记表、五端构建脚本、CMake / Gradle / iOS 伞形库与多个 CI
  workflow，且手写接线棘轮只减不增；fushi_compute 已是五端硬依赖、已有带后台线程 + Dart 原生端口事件的有状态引擎
  （音乐分析 / 超分），IPC 客户端是同一形态。移动端不调用这个域。
- Rust 持有连接、握手、重连退避、节流（非空状态至少间隔 15 s，只发最新；清空立刻发）。Dart 只发两条粗命令
  `set(activityJson)` / `clear()`，不存镜像状态。
- PresenceHub 多个来源同时存在时（边读书边放歌），取「最近一次 update / touch」且仍有效的那个：阅读类（书 / 漫画 / 游戏 /
  复习）超过空闲阈值（沿用 `reading.stats_idle_timeout_minutes`，默认 10 分钟）没有 touch 即失效；播放类（视频 / 音乐 /
  有声书）只在播放中有效，暂停即失效。

## 设置（通用 › Discord 动态，紧挨「作品隐私」）

| id | 偏好键 | 默认 |
|---|---|---|
| `general.discord_presence_enabled` | `discord_presence_enabled` | true（仅桌面显示此分区） |
| `general.discord_presence_detail` | `discord_presence_detail`（full / title / kind） | full |
| `general.discord_presence_name` | `discord_presence_name`（fushi / title / none） | fushi |
| `general.discord_presence_kinds` | `discord_presence_kinds_off`（关掉的种类列表） | 空 |
| `general.discord_presence_cover` | `discord_presence_cover` | true |
| `general.discord_presence_elapsed` | `discord_presence_elapsed` | true |
| （一次性提示） | `discord_presence_notice_shown` | false |

## 待验证

- 官方 Discord 桌面客户端是否经本地 IPC 认每次更新的 `activity.name`（社区 2026-09～11 报告说认，Discord 只为 Social SDK
  写了文档）。不认时「作品标题」退回 `status_display_type = 2`（只改成员列表那一行），「都不显示」在桌面上藏不住资料卡上的 Fushi。
- Discord Application ID 由维护者在 Developer Portal 建「Fushi」应用后填进 `kFushiDiscordApplicationId`（公开值）。
- Discord 自己的进程识别可能把 galgame 的 exe 显示成「Playing <游戏>」，Fushi 拦不住；游戏隐私对话框给出提示。
