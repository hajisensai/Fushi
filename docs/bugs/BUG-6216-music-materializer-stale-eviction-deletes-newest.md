## BUG-6216 · music-materializer-stale-eviction-deletes-newest
- **报告**：2026-12-16（集成 PR #5292 的托管 `build`：`music_stream_materializer_test`「超出总量淘汰最久没用的，刚产出的留下」第 74 行偶发红；同一份代码上一轮是绿的）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/media/music/host/music_stream_materializer.dart` 每次产出后各起一轮后台淘汰，保护对象是**排队那一刻**的成品（`_evict(keep: out.path)`）。淘汰的列目录在后台 isolate 里跑，机器忙时会晚于下一次产出：这时前一轮看到两份成品、总量超限，自己要保护的是旧的那份，于是把**刚产出、正要被流读**的新成品删掉；后一轮再列目录时只剩旧的一份，不超限，什么也不删。结果是缓存里留下旧的、丢了新的。
- **[x] ① 已修复** — 淘汰改成排队执行（一次只跑一轮），保护对象在动手删的那一刻读「最近一次产出」（`_latestOutput`），不在排队时记下。迟到的那一轮看到的也是最新成品，删的是最久没用的。
- **[x] ② 自动化测试** — 既有用例 `packages/fushi_engine/test/media/music/music_stream_materializer_test.dart`「超出总量淘汰最久没用的，刚产出的留下」就是这条竞态的见证（旧实现下前一轮列目录晚于第二次产出时红）。没有另加能稳定复现旧时序的用例：列目录在 `Isolate.run` 里，时序不可注入。
- **备注**：与 #5292 合进来的 13 条 PR 无关（这批没有动音乐流落盘），是在它的 CI 上撞出来的既有竞态。
