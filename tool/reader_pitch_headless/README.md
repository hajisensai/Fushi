# reader_pitch_headless — 竖排阅读器分页列周期真实渲染探针

仓库的分页几何守卫 `fushi/test/reader/reader_vertical_pitch_invariant_test.dart` 是**纯
代数影子**：它把「真实列周期」直接定义成 `columnWidth + gap`（名义值），所以结构上**测不出**
浏览器 multicol 实际渲染的列周期是否真等于这个名义值。这个盲点让一个**不存在**的「竖排翻页
累积偏移」问题拿到了 P0（见 `docs/bugs/BUG-405-pagination-cumulative-offset.md`）。

本目录用 headless Chrome 复刻竖排 reader 的真实 CSS（`reader_content_styles.dart` 的
`column-width: max(F, V−mt·vh−mb·vh)` + `column-gap:22px` + padding；BUG-2469 起不再多扣一个 F），逐字符量
`getBoundingClientRect().top` 拼出真实列带顶序列，从而验证真实渲染层的两个不变量。

## 用法（本机，CI 跑不到真 WebView）

```bash
cd tool/reader_pitch_headless
npm install                 # 装 puppeteer-core（不下载 Chromium，用系统 Chrome）
node band_period_probe.js   # 默认 5 组字号×视口；退出码 0=PASS 1=FAIL
```

- 默认系统 Chrome 路径 `C:/Program Files/Google/Chrome/Application/chrome.exe`，
  可用环境变量 `CHROME_PATH` 覆盖。

## 断言的不变量

- **I1**：全程所有列带的**平均列周期 ≈ 名义 pageStep**（`|Δ| ≤ 1px`）。实测各字号差 <0.2px，
  证明名义 `contentBox+gap` 就是正确的累积步进单位。
- **I2**：真实滚动到 `scrollTop=k*pageStep` 后，视口顶列相对 padding-top 的偏移在 30+ 页内
  **有界振荡**（锯齿幅度 ≈ 一个列内步进），且**净漂移不随 N 增长**（终点落在振荡带内）。

## 关键发现（为什么不是 bug）

列带顶相邻差不是单一稳态值，而是**有界锯齿**（亚像素列宽布局：多为 ~731.94，每 ~4 列回吐一个
~761.94）。**全程平均 == 名义 pageStep**。`paginate()`（`reader_pagination_scripts.dart`）每步把
目标 snap 到绝对网格 `(floor(stepScroll/pitch)±1)*pitch`（非增量 `+=pitch`），结构上误差不可累积。
原 P0 的「+185px/30 页」来自旧调查脚本用 `(bt[13]-bt[3])/10` 10 带窗口估周期撞锯齿相位偏置，
再当「每页漂移率」×30 凑出来——是**测量伪影**，不是真渲染漂移。

> 若哪天 I1/I2 真的 FAIL，那才是出现了真的列周期偏离，再按 BUG-405 备注里列的候选方向沿真实路径定位。

## 竖排纵中横居中探针（BUG-6194）

`tcy_style_change_probe.mjs` 按生产装配把竖排章节跑起来（`#fushi-cloak` + 原书 CSS +
`ReaderContentStyles.css` + 完整引擎，遮罩由引擎移除），再走生产的换样式调用
（`beginStyleReanchor` → `commitStyleReanchor`：字号 / 主题 / 上边距）与视口改尺寸，三种
view mode × 有无 DOCTYPE 各一遍。量的是截图里纵中横墨迹相对同列参照字的偏移，换样式前后
都必须在列中线上。

```bash
cd fushi && FUSHI_READER_SHELL_OUT="$(node -p 'os.tmpdir()')" dart tool/heavy.dart -- flutter test test/reader/reader_headless_shell_dump_test.dart --no-pub
node tool/reader_pitch_headless/tcy_style_change_probe.mjs   # 退出码 0=全部居中 1=有偏离
```

- 夹具写进 `FUSHI_READER_SHELL_OUT`（不设是系统临时目录），探针从系统临时目录读；设了它，dump 自动留在本机跑。
- 验别的 Chromium 版本：`CHROME_PATH` 指向 Chrome for Testing 的 `chrome-headless-shell.exe`
  或 `chrome.exe`（版本表 `https://googlechromelabs.github.io/chrome-for-testing/`）。
- `OUT_DIR=<目录>` 存每组换样式前后的整屏截图。

## Linux 滚动停下后的清晰度探针（BUG-7111）

`webkitgtk_scroll_rest_probe.py` 在真 WebKitGTK 里把页面滚到小数位置，读屏幕像素，比较带与不带
`scroll_rest_alignment_js.h` 时的清晰度。只能在装了 WebKitGTK 4.1、python3-gi、Xvfb 的 Linux 上跑，
命令与退出码见文件头。
