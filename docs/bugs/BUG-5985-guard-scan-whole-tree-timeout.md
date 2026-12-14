## BUG-5985 · 全仓扫描型源码守卫在慢节点贴着 30 秒超时
- **报告**：2026-12-08（用户：「全仓扫描的源码守卫在 self-mac 这类慢节点上贴着 30s 超时，例 magpie_per_game_upscaling_test『源码守卫 不得再有全局超分偏好读写或 UI/AppModel 入口』」）
- **真实性**：✅ 真问题（基线 100 个守卫文件一批，本机 `heavy --here -j 4`：magpie 单条用例 20.4 s、platform_channel_manifest 单条 78.9 s、duplicate_policy_naming 整个 suite 148.8 s）。根因：约 300 个测试各自 `Directory('lib').listSync(recursive: true)` + `readAsStringSync()`，同一进程里每条用例都重列、重读、重掩一遍整棵 `fushi/lib` 与 `packages/*/lib`，连带 31 MB 的 `strings.g.dart`、5.6 MB 的 `database.g.dart` 这类生成文件（例：`fushi/test/mining/magpie_per_game_upscaling_test.dart` 迁移前的 `_productSources`）
- **[x] ① 已修复** — 见下「修复」
- **[x] ② 已加自动化测试** — `fushi/test/tools/scan_scope_declaration_guard_test.dart`（自己递归列整棵源码树、不走语料的测试按 `kWholeTreeListings` 棘轮只减不增；经语料的测试数有规模哨兵）；`fushi/test/build/regex_declaration_body_guard_test.dart`「惰性字段初值与生成器 yield 出来的读盘文本照样追到」
- **备注**：慢的是「每个测试自己扫一遍」这个结构。没有加超时、没有跳过测试。

### 修复

1. **共享扫描语料** `fushi/test/helpers/source_corpus.dart`：每个进程里每个根只列一次、每个文件只读一次，原文 / 去注释（`masked`）/ 去注释与字符串（`maskedCode`）按需算、算一次缓存；语法树在 `source_corpus_ast.dart`（`SourceFile.unit`，Expando 缓存；拆成单独文件，免得纯 Dart 的 `fushi_server` 测试也拉进 analyzer）。生成文件（`*.g.dart` / `*.freezed.dart`）默认不收，确实要扫的守卫显式写 `generated: GeneratedSources.include` 并注明理由。`product_source_roots.dart` 加了 `productDartSources()`。
2. **迁移约 300 个守卫**：断言一条没删、没放宽；扫描面唯一的变化是默认不再收生成文件，逐个守卫确认过。
3. **棘轮**：`scan_scope_check.dart` 加 `isWholeSourceTreeRoot` / `isWholeSourceTreeScan`，`checkScanScopes(sharedCorpus:, treeListings:)` 把不经语料、自己递归列 `fushi/lib`、`fushi/lib/src`、`packages/*/lib` 的列目录按文件计数，对 `scan_scope_ledger.dart` 的 `kWholeTreeListings`（现有 3 条，各写了理由）只减不增，条目过期也判红。
4. **随迁移暴露并修掉的两个判据盲区**：
   - 扫描面追踪器（`scan_scope_scan.dart`）的递归深度上限是写死的数字。语料层本身占两级（形参 → 调用点实参），超过上限后有的分支被判成追不到（ffi_guard_first 因此报未追到），有的列目录干脆没被看见，后一种等于 fail-open。现在上限收成具名常量 `_kEvalDepth` / `_kElementsDepth`，各加 2。
   - 加深之后，Windows 上多冒出一处「追不到」（`legacy_support_dir_test_isolation_test.dart:99`），POSIX 上没有，同一份源码两个平台判得不一样。根因是 `diskDirProbe` 直接用 `existsSync`：Windows 会去掉路径末尾的空格，大小写也不敏感，测试里的 `'   '` 拼出来的 `fushi/   ` 就被当成真实目录。现在探测要求路径和 `resolveSymbolicLinksSync` 给出的磁盘真名逐字相同。这里不能靠列父目录来比名字：列目录本身会被扫描面守卫当成对仓库根的扫描。
   - 正则抠值守卫的数据流（`dart_source_regex_scan.dart`）原先不追两条路：实例字段的初值（`late final text = File(path).readAsStringSync()`，字段的隐式 getter 不是函数）和 `sync*` 生成器 `yield` 出来的值。迁到语料后，读盘的 Dart 源码因此被判成「纯内存字符串」，4 个文件的捕获数假性下降。现在两条路都追，捕获数回到迁移前的值，账本不动。
