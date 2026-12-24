# 3D 短片

更新视频现在都用这套做：分镜 JSON → 三四十秒的 1080p60 3D 短片。three.js 在无头 Chrome 里逐帧离线渲染（每帧多次采样累积出运动模糊、景深、软阴影），音效由 `sfx.py` 合成，不用外部素材。

下一期只换素材、改分镜，不用动 `film.js`。

## 做一期

```powershell
cd fushi/tool/update_video/film3d
python film.py <项目目录> new             # 放好示例分镜 spec.json，再把素材放进去
python film.py <项目目录> lint            # 几秒，一次列全分镜和素材的问题
python film.py <项目目录> draft --review  # 低清草稿 + 送模型审片，意见在 review/review.md
python film.py <项目目录> final           # 成片 film.mp4；分镜写了 publish 就一起出发布包 kit/
```

改完再跑同一条命令即可，每一步都有缓存：改一句文案只重渲那一段，只改音效只重新混音，换一段录屏只重切那一段。看某几秒的静帧用 `still 0.8 9.9`。

| 步骤（RTX 4070 Ti） | 全新 | 改一处 |
|---|---|---|
| 切素材、抹匀滚动 | 75 秒 | 只切改的那段 |
| 草稿（540p、30 帧） | 约 3 分钟 | 每 2 秒画面约 10～30 秒 |
| 成片（1080p60、32 次采样） | 约 18 分钟 | 每 2 秒画面约 1～2 分钟 |
| 混音 + 检查 | 15 秒 | 15 秒 |
| 模型审片 | 5 分钟左右，在云端跑 | 同左 |

改 `film.js` 或配乐节拍会让全部画面重渲。

## 准备（每台机器一次）

```powershell
npm ci
python -m pip install --target pylib fonttools skia-pathops   # 另需 numpy、Pillow
```

还要 Chrome、node（不在默认位置用环境变量 `CHROME` / `NODE`）、带 `h264_nvenc` 的 ffmpeg、思源黑体 / 宋体可变字体（路径在 `film.py` 的 `FONTS`）、审片用的 `agy`。

## 项目目录（不入库）

| 路径 | 内容 |
|---|---|
| `spec.json` | 分镜 |
| `posters/posters.json` + 图 | 封面墙，`[{"file": "…"}]`，至少 160 张，每部作品只放一张 |
| `clips/*.mp4` | 录屏母版（`record.ps1` 录完直接放进来，有原声的带着原声） |
| `bgm.m4a`、`icon.png` | 配乐、应用图标 |
| `work/`、`review/`、`kit/` | 生成的：缓存、审片意见、发布包 |

## 分镜

时间单位是**拍**（`bgm.beat` 秒一拍，`bgm.first` 是第一拍的时刻，换配乐要重新量）。片头固定 14 拍、查词段 9.6 拍、片尾 13.7 拍；`pages`（媒体库各页）和 `features`（功能段）各写自己的 `beats`，条数可以增减，后面的段自动顺延。总拍数没落在小节上时 `lint` 会说该加减多少。

- `titles`：正好四个词，少了会空出一截隧道。
- `src` / `from`：录屏文件和起点秒数。`scroll` 写滚动区和不跟着滚的按钮框（1920×1080 坐标），写了就把录像里忽快忽慢的滚动抹匀。
- `pages`：每页至少 5 拍。页与页之间是整块屏滑走、后一块顶上来，不在同一块屏里硬切：app 切页本来就是一帧换掉，剪短了看着就是「闪一下」。
- `features`：起点选在加载完之后，别从进度条开始；结束时一句话要说完、唱完。
- `audio`：功能段写了就放录像原声，配乐让开 `duck` 分贝。歌词段必须写，不然画面上的歌词和配乐唱的不是同一首；朗读段也要写，不然听不出是「有声」。
- `lookup.click` / `clickBeat`：录像里点在哪、第几拍点的，用来画波纹。
- `sfx`：`at` 写「段名[.序号][±拍]」，`gain` 是相对该处配乐的分贝，`duck` 是让配乐临时让开多少分贝。可用的声音是 `sfx.py` 里的函数名。宁少勿多，只给有重量的动作配。
- `publish`：发布包文案，字段见 `../template.json`；`cover.at` 是成片的第几秒。

## 检查与审片

出片时自动查黑帧、卡帧、意外硬切、闪白、响度，没过会退出 1。画面好不好、音效该不该加，由能看视频的多模态模型审，流程见 [release-video.md](../../../../docs/agent/release-video.md#多模态审片)。
