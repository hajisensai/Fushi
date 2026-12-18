## BUG-6272 · 视频源分组里的文本过滤条件被填成它自己的名字
- **报告**：2026-12-18（处理 PR #5379 的 SonarCloud 复杂度问题时发现）
- **真实性**：✅ 真 bug（根因 `third_party/m_extension_server/upstream_src/server/src/main/kotlin/mextensionserver/impl/MihonInvoker.kt:944`：`convertAnimeFilterList` 的分组子项 `text.state = dataGroup.name ?: ""`；漫画那份（同文件 `:854`）早由构建补丁改成 `stateString`，视频这份漏了）
- **[x] ① 已修复** — 两个转换器的取值全部经同一组 `JFilterList` / `JGroupFilter` 访问器（`overlay/.../impl/MihonInvoker.kt`），分组文本读 `stateString`（PR #5379）
- **[x] ② 已加自动化测试** — sidecar `FilterConversionTest`（漫画 / 视频各一遍全部过滤类型，含分组文本）
- **备注**：桌面 sidecar 才有；Android 宿主的 `applyBridgeAnimeFilters` 一直读 `stateString`。

### 根因

宿主把用户填的过滤值按名字回传（`JFilterList`，分组子项是 `JGroupFilter`）。上游 M-Extension-Server 的漫画与视频转换器是两段逐行复制的代码；Fushi 的构建补丁给 `JGroupFilter` 加了 `stateString`，只改了漫画那段。视频源里放在分组内的文本框于是被填成框自己的标签（例如「Author」），搜索带着错误的条件发出去。

### 修法

两套过滤类型是互不相干的类层级，所以仍各有一个按类型分派的函数，但每个值都从同一组访问器读（`checkBoxState` / `sortState` / `booleanState` / `intState` / `textState`），两边不能再各写一种取法。
