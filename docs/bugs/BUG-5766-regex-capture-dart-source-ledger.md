## BUG-5766 · 源码守卫拿正则捕获 Dart 源码原文（非抠值档）存量 136 个测试文件 244 处
- **报告**：2026-12-02（来源：#4785 第四轮复审「正则取源码守卫只认 pattern 写法」，分支 fix/devreds-nits-reader-media）
- **真实性**：✅ 测试侧缺陷，与 BUG-5760 / BUG-5762 / BUG-5764 同一类：正则扫的是带注释的原文，注释掉的代码照样被当成真实现。
  `fushi/test/build/regex_declaration_body_guard_test.dart` 改成认用途（`fushi/test/helpers/dart_source_regex_scan.dart`：
  `<re>.firstMatch / allMatches / matchAsPrefix(<text>)` 与 `<text>.replaceAllMapped / replaceFirstMapped / splitMapJoin(<re>, …)`，
  pattern 有捕获组、text 是 Dart 源码，两头按数据流追到定义，含构造器字段、模式解构、集合里的正则）后，「抠值」档
  （锚点 `=` / `=>` / `{` / `label:` 后紧跟捕获组）已清零（偏好键扫描器那几处经 BUG-5762 改成 AST 后清零，不是看不见）；
  其余捕获（拿正则结果断言名字列表、调用点、键名等）第五轮复审后按新口径重盘为 145 个文件 257 处（拿字符串当 Pattern 的
  `'\n'.allMatches(src)` 一类不再算——字符串没有组；经构造器字段、`replaceAllMapped` 拿到的捕获新算进来）；第六轮
  复审后扫描器跨文件追相对 import 的语料 helper、static 成员、tear-off / 级联、`buf.writeln(x)` 写入，插值里
  `${RegExp.escape(x)}` 的括号不再误当成组、列目录（`listSync`）不再算读内容，重盘为 134 个文件 229 处（新判中的
  视频页守卫 8 处——复审点名的 6 处加 `video_episode_panel_entries_memo` 2 处——与新判成抠值的
  `srs_store_ownership`、`reader_js_bridge` 各 1 处已改走语法树；按文件补进账本的是 `native_always_no_fallback` +2、
  `schema_doc_version_matches_migration` +2（`queue.add(x)` 一类写入新追到的 Dart 派生文本）与 `reader_js_bridge` 1 处
  （JS 与 Dart 拼在一份语料里找 `fushiBridge.emit`））；合入 develop 后其新增 / 改动的测试按现状登记（`online_source_host_guard` 10、
  `model_asset_provisioning_guard` 5、`shortcut_surface_plan` 1，`shortcut_channel_wiring_guard` 清零），合计 136 个文件 244 处，冻结在
  `fushi/test/build/regex_dart_source_capture_ledger.dart`。例：`fushi/test/helpers/storage_derivation_scan.dart`、
  `fushi/test/ops/process_local_id_guard_test.dart`。
- **口径**：只认带捕获组的匹配。不带组、只拿 `group(0)` / `stringMatch` 的整段匹配，与 `hasMatch` / `contains(RegExp)`
  存在性断言同样扫带注释的原文，但不从源码里取出东西，不在本守卫判据内；它们随本 BUG 分批改 AST 时一并换掉，
  届时再定是否扩判据（守卫文件头写明）。
- **[ ] ① 未修复** — 方案：按目录分批改走 `fushi/test/helpers/dart_decl_ast.dart`（`DartSource.initializer` / `body` /
  `callsNamed` / `namedArgumentOf` / `namedArgumentNodes` / `nodesOf`），改完一个文件就把账本登记数改成现状（清零删行）。
- **[x] ② 已加自动化测试** — `regex_declaration_body_guard_test.dart` 的账本对账：新增文件或某文件登记数变多即红，变少也红
  （要求同步改账本），自检覆盖命名实参、`+` 拼接、变量、形参传入、for-in `.dart` 过滤、构造器字段、record 解构 for-in、
  `replaceAllMapped`、外部类型读取调用，CSS / 生成文本 / 字符串 Pattern 不算。
- **扫描器漏判（2026-12-02，#4823）**：账本数不等于真实存量。`fushi/test/build/native_always_no_fallback_guard_test.dart`
  里还有对**掩码后的 Dart 源码**做的捕获，扫描器（`dart_source_regex_scan.dart` 的 `isDartSource` 数据流）没认出来：
  - `_Entries.firstRef` 的 `_thenMember.matchAsPrefix(text, m.end)?.group(1)`（`text` 是 `try` 体切片，来自 `_Parsed.code`）：
    不在账本里。实测这个守卫 import `test/helpers/dart_decl_ast.dart` 之后才判中，账本数随之 +1（8 → 9），import 撤掉又回到 8。
    `dart_decl_ast.dart` 的 `DartSource` 也有一个 `code` 成员，所以疑似扫描器按**名字**解析 `file.code` 这类实例成员，
    而不是按接收者的静态类型——**同一行代码判不判中，取决于 import 图**，不看真实来源。
  - `_redeclares` 的 `_parameterList.allMatches(code)`：#4823 之前同样没判中；#4823 把规则 1 / 5 改成语法树之后（import 图
    没变）它被判中了，现计在该文件的 8 处里。具体是哪处数据流变化触发的，没再细查。
  根因在扫描器：实例成员要按接收者的声明类型解析，同名成员不能互相串；追不到的就按「来源未知、保守算是」处理，
  不能静默不算。改扫描器时会重盘全仓账本（可能多判出一批），归本 BUG 的方案一并做。
- **备注**：不改产品代码。
