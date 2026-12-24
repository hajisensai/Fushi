# UI 性能全自动检测

一条命令量真 app（profile 构建、窗口在屏外、不抢焦点）的 UI 帧时间，并把优化前后两份构建交替跑、自动判定变好还是变差。只支持 Windows。

```bash
# 在 fushi/ 下
dart tool/ui_perf.dart run                         # 量当前工作树，最卡的场景排最前
dart tool/ui_perf.dart check                       # 对比与 origin/develop 的合并基点
dart tool/ui_perf.dart check --base=<提交或分支>   # 对比指定版本
```

优化流程：`run` 找最重的场景 → 改 → `check` 看判定。单个场景要看是谁慢，再用对应的 `integration_test/*_perf_itest.dart`（带 timeline / CPU 采样）。

## 量什么

场景在 `integration_test/ui_perf_suite_itest.dart`，数据是本机真实书库的固定副本（见下节）：

| 场景 | 内容 |
|---|---|
| `startup` | 从起进程到首页出现（`homeMs`），以及之后 4 秒 |
| `tab-first/*`、`tab-revisit/*` | 首次切到某页、再次切回（一次启动内 3 轮取中位数） |
| `idle/*` | 停在某页不动 1 秒；出帧就是白耗电 |
| `scroll-cold/*`、`scroll-warm/*` | 真实滚轮路径滚动，第一趟与第二趟分开 |
| `detail-open/*`、`detail-close/*` | 推入 / 退出视频合集详情页 |

## 数据集

首次运行时从安装版设置的「数据存储位置」（`--data-root=` 可另指，目录下要有 `support/fushi.db` 与 `documents/`；没改过位置的安装两者不在同一个根下，不支持）只读抽取一份，之后每次都用同一份，优化前后才可比；`--refresh-library` 重新抽。实现在 `integration_test/helpers/real_library_fixture.dart`。

- 搬：书、漫画、视频、合集、刮削资料、音乐、游戏的条目，阅读进度与学习记录，封面原图（没有封面文件的专辑从曲目里截内嵌封面）。
- 不搬：账号、同步、下载、订阅、扩展、偏好。图片的远端地址改指本机关闭的端口，不联网。
- 视频、音频、书正文只有占位文件：只量书库界面，不量播放和打开书。
- 含用户的书名与学习记录，只留在本机，不入库、不上传、不贴进 PR。

## 固定条件

- 默认钉 4 个物理核、内存额度 4 GB（`--cores=` / `--mem-mb=`），app 高于正常优先级；撞到内存额度算没量成。
- 起测前等空闲内存。别的程序仍可能用到同几个核，GPU 和频率钉不住，所以判定靠交替启动，不靠单次数字。

指标：`buildP90/Max/Total`（UI 线程）、`rasterP90/Max/Total`（栅格线程）、`jankFrames`（任一段超过 16.7 ms 的帧数）、`stallMax`（UI 线程最长一次被堵）、`settleMs`（操作到画面落定；上限 1 秒，图片还在解码时放宽到 5 秒）、`decodes` / `decodeP90`（图片解码张数与耗时）、`imagesMs`（操作到最后一张图解码完）、`peakMb`（进程树峰值内存）。

报告末尾的「静止时是谁在要帧」列出静止窗口里要帧的调用栈。

主页被弹窗盖住、滚轮没让页面动、app 有没接住的异常，都算没量成（退出码 2），不出数字。测试框架默认画完一帧就再要一帧，套件里的 `_ProbeBinding` 去掉了这个行为；别的 `*_perf_itest.dart` 没去掉，它们的静止帧数不可信。

## 怎么判定

- 两份构建各用自己的数据根，同一时段交替启动，每对换一次先后；默认 3 对，有任何变化再补 2 对确认。
- 一项指标要同时满足四条才算变化：两侧样本完全不重叠、中位数差超过绝对下限、超过 15%、超过任一侧自己的波动范围。一次判四百多项，5 对时同版自比仍有约 5% 的概率冒出至少一项「变差」（2026-12-24，15 次同代码启动重采样）；只有一项孤零零变差时重跑一次再信。`--runs=` 可加对数。下限表在 `tool/ui_perf/ui_perf_compare.dart`。
- 基线有、现在量不到的场景按失败处理（内容一屏放得下的页面没有滚动场景，改版后可能因此缺）；基线没有的新场景不判。
- 两侧出帧数差超过 15% 时不判 `buildP90` / `rasterP90`：少出空帧会抬高分位数。
- 退出码：0 没有变差，1 有变差或缺场景，2 没量成。

## 存放位置

都在主 checkout 的 `fushi/.codex-test/ui-perf/`（不入库，各 worktree 共用）：`builds/`（按源码内容存档，同内容不重建，留最近 6 份）、`library/`（数据集）、`results/<时间>/`（`report.md`、原始 JSON、日志、灌库时每页的截图）。基线没有存档时在 `../fushi-wt/ui-perf-base` 里自动构建。

构建经 `heavy.dart` 排队；测量直接起 exe，因为 heavy 的 Job 会把进程树压成低于正常优先级。
