## BUG-7021 · TyranoScript 退出瞬间正在取的语音被改按时间猜，可能配错台词
- **报告**：2026-12-31（审查外部 PR #5882 时发现，代码推断；真游戏上没有复现过）
- **真实性**：✅ 真 bug，单元测试可复现。「这句的语音只认 DOM 事件」这条归属被当成连接 / 会话的状态，收尾时随手清掉，而在途的制卡取音每一轮都重新来问：
  - 退出：`GalTyranoDomBridge.dispose` 清空 `_voiceOwnedLines`（#5882 头提交 `gal_tyrano_dom_bridge.dart:313`，拆分前没有这一句，是拆分引入的回归），`GalHookSessionController._waitForPairedResourceAudio` 的下一轮就把这句当普通行，按时间戳去 native 语音目录里找。
  - 断线（拆分前就有）：`_releaseConnection` 清空语音组，在途原件取回来被丢掉，行永远停在「匹配中」；已定论「无语音」的行也因为找不到组而重新走等待窗和按时间取的 PCM / 混音兜底。
  - 停源（拆分前就有）：没取完的原件继续往宿主当前的语音目录写（可能已是下一局），下一局的语音还要排在它后面。
  - 同一循环里的非 DOM 行：停源清掉 `_lineTextEventIdCache` 后，等到一半的取音丢掉文本事件编号，从按事件配对退回只按时间配对。
- **[x] ① 已修复** — 归属改记在行上（`_voiceOwnedLines`：行 → 语音组），断线、停源、销毁都不清；取原件归停源代次而不归连接：断线后照样取完、绑回自己那句，停源 / 销毁后作废、不落盘，行收束成 missing，取音直接以「没拿到」收口（`lineVoiceAbandoned`），不再往下走按时间的兜底；取原件队列每代次一条；取音循环记住已知的事件身份，不因缓存被清而降级。
- **[x] ② 自动化测试** — `fushi/test/mining/gal_hook_session_controller_test.dart`（退出 / 断线 / 无语音结论 / 事件身份四条）、`fushi/test/mining/tyrano_dom/gal_tyrano_dom_bridge_test.dart`（停源、销毁两条）。
- **备注**：没有在真实 TyranoScript 游戏上验证，支持状态仍是「已实现、未实机验证」。
