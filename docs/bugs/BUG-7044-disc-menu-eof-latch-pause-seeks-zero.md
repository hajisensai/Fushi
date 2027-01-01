## BUG-7044 · 从原盘菜单进正片后，按暂停直接跳回 0:00
- **报告**：2027-01-01（用户：「我播放暂停直接给我回到0了」，Windows，蓝光原盘《劇場版 BanG Dream! Episode of Roselia Ⅱ》）
- **真实性**：✅ 真 bug。根因在 media_kit 1.2.6 `lib/src/player/native/player/real.dart` 的 `eof-reached` 处理：只认 `true`，丢掉 `false`。
  - 原盘菜单是一段 1 秒的片段，放完停在片尾：mpv 报 `eof-reached=1`，但 `pause` 仍是 `no`；media_kit 记成 `completed=true, playing=false`。
  - 选正片后由光盘 VM 在同一次 load 里切标题，没有 `Player.seek` / `Player.open`，mpv 报 `eof-reached=0` 后接着播，`pause` 没有变化也就没有事件。media_kit 的两个状态都停在旧值。
  - 用户按暂停 → `playOrPause()` 看到 `completed` 就先 `seek(0)`（「播完重看」），再 `cycle pause`，于是停在 0:00。
  - 证据：用户当晚诊断日志 22:39:55 有 `eof: position=959ms duration=1000ms`（菜单片段，不是 72 分钟的正片）；进度库里正片的位置是 42 ms（一帧）。用 app 随包的 `libmpv-2.dll` 打开同一张盘的 `bd://menu` 走「菜单 → 选正片」，录到的正是 `eof-reached=1`（`pause=no`）→ `discnav select` → `eof-reached=0`；直接播同一个 m2ts 则暂停 / 播放 / 跳转都正常。
- **[x] ① 已修复** — media_kit 补丁新增 `_onEndOfFileLeft()`：`eof-reached` 回到 false 时清掉 `completed`；mpv 在片尾没有暂停过的，同时把 `playing` 恢复为 true。所有不经 `Player.seek` 离开片尾的路径（光盘切标题、片尾逐帧后退、脚本下发的原始 `seek`）一并覆盖。
- **[x] ② 已加自动化测试** — `fushi/test/third_party/media_kit_eof_left_test.dart`（真 libmpv）：片尾不暂停时离开片尾后按暂停停在原处；片尾已暂停时离开后按播放从原处继续；真停在片尾时按播放仍从头重看。去掉修复后前两条变红。
- **备注**：没有在装好的 app 里用这张盘复测整条路径（菜单 → 正片 → 暂停）。
