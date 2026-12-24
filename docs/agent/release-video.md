# 版本更新视频与发布包

> [CLAUDE.md](../../CLAUDE.md) 的子文档。发版时做更新视频、官网预览、B 站 / 小红书 / 抖音素材前读。

## 一期的流程

1. 复制 `fushi/tool/update_video/template.json` 成 `<版本>.json`，定分镜。功能要能在测试里驱动才录，驱动不了的进 `flash` 文字快闪。
2. 新场景：在 `fushi/integration_test/site_preview_*.dart` 写，并登记到 `fushi/tool/site_previews/scenes.json`（守卫 `test/build/update_video_rig_guard_test.dart` 核对两边）。
3. 在 `fushi/` 下一条命令录制 + 合成 + 出发布包：
   ```powershell
   pwsh -File tool/update_video/build_update_video.ps1 -Spec tool/update_video/<版本>.json `
     -Uv <素材夹具> -Bgm <音乐> -Out D:\path\Fushi-<版本>.mp4 -Ffmpeg <ffmpeg 8.1 以上>
   ```
   产物：横版 `Fushi-<版本>.mp4`（1080p60）、竖版 `-vertical.mp4`、发布包 `-kit\`。
4. 只改文案 / 顺序：加 `-Clips <上次打印的片段目录>`，不重录。先看节奏加 `-Draft`。
5. 过一遍 `-kit\report.md`，由用户确认后再发。**工具只出文件，不登录、不发布。**

## 录屏怎么工作

- 窗口在主显示器内**隐形**（DWM cloak，`FUSHI_TEST_CLOAKED`）：照常合成、能录到完整物理像素，桌面上什么也看不到，可以照常用电脑。别锁屏 / 熄屏。
- 不要改回「停在屏外」：DWM 会裁掉屏外的 swapchain，录到的是黑帧。
- ffmpeg `gfxcapture` 按窗口句柄录（要 8.1 以上，`FUSHI_CAPTURE_FFMPEG` 可固定路径），不会录到别的窗口。产物是变帧率：画面不动就没有新帧，时间线里的 `durationMs` 供后期补齐末尾并重采样。`max_framerate` 不要设 60，节流会和 vsync 错拍，实得约 40 帧。
- 时间线零点是第一帧经过滤镜时打印的墙钟，剪辑点、混音都以它为准。

## 画质链路

录制 2880×1620（4K 屏 200% 缩放）→ `postprocess.dart --master` 保留分辨率与 60fps → `compose.py` 只缩放这一次。全程 bt709 并写明标记。音频中间产物用 PCM，最后才压 AAC。官网预览不带 `--master`，仍是 30fps 小体积。

## 画面风格：拼贴

所有者 2026-12-24 定：对外视频用拼贴风格。画法在 `collage.py`，版面在 `compose.py` 的 `Painter`。

- 手帐纸底 + 撕纸 + 胶带；标题是剪报字，一字一张纸片；录屏当照片贴在页面上，字幕条贴在录屏**外面**，不挡 app。
- 纸片按 12 帧一格落下（定格动画），不做平滑缓动；录屏本身保持 60fps。每段换一页底，段间直接切。
- 录屏画面固定取景，不推镜、不缩放。竖版看不清时用 `vertical` 选定取景范围。
- 分镜顶层 `"stickers": "D:/…"` 给一个图片目录（轻小说封面等），会贴在页面边上。
- **书架素材用二次元作品**：在素材夹具里放 `library/library.json`（格式见 `site_preview_library_seed.dart` 文件头），录制时首页和书架用它播种。素材从本机书库复制，不入仓库。官网截图不走这条，仍用授权核实过的公有领域 / CC 素材。

## 节奏

- **两版各写各的**：`"on": {"vertical": {"to": 8, "caption": "…"}}` 覆盖该版式下的字段。竖版截短、文案更短。
- 一段只讲一件事，按「想做什么 → 点一下 → 出结果」剪，点击前的等待剪掉；最抓人的结果放在前 3 秒；字幕条 6～14 个字，写用户得到什么，不写功能名；全片 2～3 个高潮段，中间留一段缓的。

## 发布包

`publish_kit.py` 按分镜的 `publish` 段出：

| 平台 | 内容 |
|---|---|
| B 站 | 标题、简介（章节时间戳由成片 manifest 自动生成）、16:9 与 4:3 两张封面 |
| 小红书 | 3:4 图文（封面 + 每个片段一张）、正文 |
| 抖音 | 竖版视频、竖封面、正文 |

自动检查不过会退出 1：小红书 / 抖音出现网址、别的平台名或联系方式；标题与正文超长；没填的占位；「公测」「应用商店」等口径问题。图片里的字查不了，按 `report.md` 人工看。
