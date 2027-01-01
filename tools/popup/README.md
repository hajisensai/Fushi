# 查词弹窗脚本 popup.js 的真源

`src/` 是真源，**以后只改 `src/`**。`fushi/assets/popup/popup.js` 是按文件名顺序逐字节拼出来的产物，
两份扩展 `vendor/popup.js` 又是它的拷贝，三份都入库、都不手改。运行时仍只加载一个 `popup.js`。

```
tools/popup/src/*.js ──▶ fushi/assets/popup/popup.js ──▶ tools/browser-extension/vendor/popup.js
                                                     └─▶ fushi/assets/browser_extension/vendor/popup.js
```

| 模块 | 内容 |
|---|---|
| `src/00-core.js` | 渲染、音频、制卡、词典排版、多栏布局等其余全部 |
| `src/70-interactions.js` | 滚轮缓动与墨水屏翻页步进、选词与复制、释义内链点击、悬停 / Shift 嵌套查词扫描、滚动条自动显隐 |
| `src/75-article-browse.js` | 词典翻阅整条阅读呈现（横 / 竖排翻页、手势、锚点定位）与查词结果里的「翻阅」桥 |
| `src/80-entry-head.js` | 词条头一行、放不下时的收起 / 第二排、「⋯」菜单 |
| `src/85-mine-menu.js` | 长按 / 右键「＋」的菜单（牌组、制卡方案、高级制卡） |
| `src/87-settings-panel.js` | 弹窗内整页的「弹窗设置」面板（应用外查词窗、浏览器扩展）与写设置的出口 |
| `src/90-toc-search.js` | 目录 + 内容内搜索 |
| `src/95-jump-bar.js` | 上 / 下一个词典、词条的跳转动作与弹窗外侧的跳转条（竖条 / 词典书签）；文件末尾是目录 / 跳转条共用的调试出口 `__fushiTocDebug` |

## 改 popup.js

1. 改 `src/` 里对应的模块。
2. 在仓库根跑 `node tools/browser-extension/scripts/sync-mirrors.mjs --sync-popup`：拼装 popup.js 并同步两份扩展拷贝。
3. `src/`、`popup.js` 和两份 `vendor/popup.js` 一起提交。

校验：`node tools/popup/build-popup.mjs --check`，测试：`node --test tools/popup/build-popup.test.mjs`。
CI 里 `sync-mirrors.mjs --check` 和 `fushi/test/build/popup_js_bundle_guard_test.dart` 都会拦漂移。

`popup.css` / `popup.html` / `selection.js` 没有拆，仍直接改 `fushi/assets/popup/`。

## 拆分前开出的分支怎么搬

直接改过 popup.js 的分支不用手工把改动抄进 `src/`：

1. 合入（或 rebase 到）带 `tools/popup/src/` 的 `develop`。popup.js 有冲突就在 popup.js 里照常解完；
   两份 `vendor/popup.js` 的冲突任取一侧，第 3 步会重新生成。
2. `node tools/popup/build-popup.mjs --split`：按各模块开头几行认出边界，把 popup.js 切回 `src/`。
3. `node tools/browser-extension/scripts/sync-mirrors.mjs --sync-popup`。
4. `git add` `src/`、`popup.js`、两份 `vendor/popup.js`，提交。此后只改 `src/`。

已经合进来才发现守卫红的，从第 2 步开始做即可。

git 看不出这类漂移是冲突，所以脚本自己拦：popup.js 里有还没搬回 `src/` 的改动时拼装会拒绝执行，
`src/` 里有还没拼装的改动时 `--split` 会拒绝执行。确认要丢弃那一侧才加 `--force`。
`--split` 报「定位不到开头」说明模块开头几行被改过：先在 popup.js 里还原那几行，拆完再到 `src/` 里改。

## 再拆一个模块

模块清单就是目录：文件名 `NN-名字.js`，数字定执行顺序。把一段连续代码从原模块剪到新文件（切在顶层语句
之间，新文件开头留一段能认出来的标题注释），拼装结果应当一个字节都不变。

所有模块在同一个脚本作用域里，不是 ES 模块：不能写 `import` / `export`，顶层名字互相可见、不能重名。
`node tools/popup/bench-popup.mjs` 比较单文件与多文件的编译耗时。
