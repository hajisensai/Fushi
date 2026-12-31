# 词典页「翻阅」模式（MDX 阅读器）技术 spec

日期：2026-12-10　状态：草案（功能本身用户已确认要做；文中「待决」项需拍板后才动对应批次）
设计稿：`D:\temp-user\fushi-dicttest\design\index.html`（四张画板：① 查词 + 桥 ② 翻阅·检索 ③ 翻阅·索引 ④ 手机）

## 0. 前提与合规检查

- **黑名单**（`docs/agent/feature-blacklist.md`）：逐条核对，无冲突。本功能不做自动注音（竖排 / 横排只显示词典自带的 ruby）、不引入形态素分词器（翻阅的「前方一致」等是对键表做字符串匹配，查词模式的变形还原 + 最长匹配不动）、不接 AI。
- **只按 MDict 通用规范 / 事实标准实现**：不为任何一家资源写特例（moopoint 物書堂转换版的 `data-mk-search-query` 占位壳、`monokakido-search/rows-*.js` 私有分类索引、`MONOKAKIDO:80:*` 内部键都不认；**这一条已被 2026-12-24 的决定取代，见本条末尾与 §7.5**）。通用 MDX 能稳定提供的分栏只有「词条」（键表）和「全文」（释义全文检索）；「惯用句 / 汉字 / 例句」分栏列为待决 D1。 **（2026-12-24 用户重开）**：对物書堂转换版认它自带的检索索引、竖排声明与检索占位，见 §7.5；别家资源仍按通用规范。
- **前置修复**：同一 headword 多条记录全部保留、`@@@LINK=` 解析到目标 headword 的全部记录。这一条在 `D:\fushi-wt\dict-render-survey` 分支上修（未提交改动：`native/fushidicts/fushidicts_src/mdx/mdx_reader.cpp` 的 `target_index` 改成一对多，配 `tests/mdx_duplicate_key_redirect_test.cpp`、`docs/bugs/BUG-6044-mdx-duplicate-key-records.md`）。本 spec 把它当前提，第 1 批开工前它应已合入 `develop`。
- **命名**：「浏览」模块（在线源）已占用 `browse`（`docs/agent/online-sources.md`）。为避免同词两义，本功能的代码名一律带词典前缀：Dart / i18n 用 `dictBrowse*` / `dict_browse_*`，原生用 `headwords_*`（按数据命名，不按功能命名）。合入时在 `docs/agent/naming.md` 加一行「词典翻阅 → `dictBrowse`（恒带 dict 前缀）」。英文词的最终选择见待决 D9。
- **架构**：键表索引和 `key.index` 同属词典磁盘格式，放在已有 C++ 模块 `fushidicts` 里扩展（CLAUDE.md「已有 C++ 模块不改写」）；Dart 只发粗粒度命令、不持镜像状态。书签 / 历史是普通用户数据，走 Drift。

## 1. 目标与非目标

目标：
1. 词典页一个页面、两种模式：「查词」（现状，不改）与「翻阅」（新增）。
2. 翻阅·检索：按词典组检索键表（前方 / 完全 / 后方 / 部分一致），候选按词典分组，右侧整条阅读（工具栏、上一条 / 下一条、词条内目录、字号、书签、制卡，`entry://` 跳转，划词弹现有查词弹窗）。
3. 翻阅·索引：当前词典按首字分段浏览（日语词典是五十音 + A–Z + 記号）、付録列表（以 `:` 开头的特殊键）、「关于」（MDX 头部 Description）；竖排词典整屏竖排、横向翻页。
4. 手机：没有模式开关，改成偏好；查词结果卡片上的「翻阅 ↗」推入候选页 → 词条页。
5. 桥：查词结果里的 MDX 卡片头部「在 X 中翻阅 ↗」、卡片底部「本词典还有 N 个候选」。

非目标（本 spec 不做）：读取任何资源私有的分类索引（待决 D1）；查词模式的任何行为变化（例外：`entry://` 的解析口径见待决 D6）。

## 2. 现状事实（已核对代码）

| 事实 | 位置 |
|---|---|
| 键索引是哈希索引：`dict_index::locate(hash, key)` 只能精确查找，`for_each_location` 只能无序整本枚举，没有有序 / 前缀 / 相邻能力 | `native/fushidicts/fushidicts_src/hash/dict_index.hpp:100`、`:103-114`；`hash/key_index.hpp:28-280`（桶表，29 位 tag） |
| `DictionaryQuery` 只有 `query` / `query_frequencies` / `query_kanji` / `get_media_file` / `get_styles` 等，精确比对 `expr != expression && reading != expression` | `fushidicts_include/fushidicts/query.hpp:146-155`；`fushidicts_src/query.cpp:716` |
| 记录自带原始键：term 记录 = `[u8 type=0][u16 len][headword][u16 0][u64 glossary_off][u32 glossary_size][u8 0][u8 1]['*'][u8 0]` | `fushidicts_src/importer.cpp:1353-1374`（`SimpleEntryAccumulator::add`）；`hash/dict_index.hpp:40-44`（`record_has_key`） |
| 同一 headword 的多条记录由 offset 表 `[u32 count][u64 x count]` 表示（`location.single == false`） | `hash/key_index.hpp:179-184`、`hash/dict_index.hpp:49-67` |
| 相同 glossary 只存一个 blob（按 XXH3 去重），`@@@LINK=` 别名因此与目标共享 blob | `importer.cpp:1330-1350`（BUG-1665 注释） |
| MDX 流式解析：普通条目按键表顺序到达，`@@@LINK=` 别名在之后统一到达；解析不了的 `@@@LINK=` 被导入端丢弃 | `fushidicts_src/mdx/mdx_reader.hpp:55-58`；`importer.cpp:1638` |
| 记录区一次性写在 glossary blob 区之后，写完即释放内存里的 `records.data` | `importer.cpp:2255-2298`（`finish_simple_dict`，释放在 `:2279`，建索引在 `:2286`） |
| MDX 头部只取了 `Title` / `Encoding` / `Encrypted` / `GeneratedByEngineVersion`，**没取 `Description`**；`index.json` 只存 title | `mdx/mdx_reader.cpp:255`、`:270`、`:295`；词典目录 `index.json` 实物 `{"title":"大辞林","format":3,...}` |
| 「已导入词典免重导自愈」先例：sidecar 记 blobs 大小 + 判据版本，缺失 / 失效就后台整本扫描回填 | `query.hpp:117-122`、`query.cpp:1127`（`ensure_redirect_glossary_flag`）；`util/redirect_glossary.hpp:55-66`；Dart 侧 `packages/fushi_dictionary/lib/src/engine/fushidicts.dart:575`（`ensureRedirectFlags`）、app 侧 `fushi/lib/src/models/dictionary_maintenance_service.dart:190` |
| 引擎 isolate 命令分两类：读内容的 `_ContentCmd`（先装完待装集合再执行），维护类 `_CmdMaintain` | `packages/fushi_dictionary/lib/src/engine/engine_isolate.dart:58`、`:72`、`:148` |
| 词典页宽窄两套布局：`_isWideLayout`（expanded ≥ 840）→ `_buildWideLayout`（左栏搜索 + 历史，右栏结果），窄屏单栏 | `fushi/lib/src/pages/implementations/home_dictionary_page.dart:847`、`:969`、`:1012`、`:1100`、`:1161` |
| 结果区与弹窗共用 `DictionaryPopupWebView`，输入是 `DictionarySearchResult`；`onLinkClick(query, rect)` 只给查询词 | `fushi/lib/src/pages/implementations/dictionary_popup_webview.dart:433`、`:478`、`:545` |
| 弹窗里 MDX 的 `entry://词` 现在取**可见文字**转成重查（BUG-767 / BUG-2456），`entry://#id` 是页内跳转 | `fushi/assets/browser_extension/vendor/popup.js:11629-11660`、`:4760`、`:11724` |
| 词典格式标识 `formatKey`：`MdictFormat.uniqueKey` 是 `'mdict'`，但本机导入（MDX / DSL / Yomitan 都走 native 导入器）一律以 `'yomichan'` 落库，**不能按 formatKey 认 MDX**；可翻阅与否看引擎 `headwordStates`（Yomitan 等回 `unsupported`）。第 4 批 itest 实测发现 | `packages/fushi_dictionary/lib/src/engine/dictionary.dart:149`；`fushi/lib/src/models/dictionary_import_manager.dart`（`persistDictionary(formatKey: 'yomichan')`） |
| DB schema v187；查词历史表存整份结果 JSON | `packages/fushi_core/lib/src/database/db_schema_version.dart:8`；`tables.dart:520-525`（`DictionaryHistory`） |
| 偏好键经登记表声明 | `fushi/lib/src/prefs/app_pref_keys.dart`（例 `:351-356`）；读写在 `fushi/lib/src/models/preferences_repository.dart`（例 `:3510-3516`）；设置项在 `fushi/lib/src/settings/settings_schema_lookup.dart` |
| 词典域操作仍是手写 `CtlRoute`（旧路径只减不增），`specs/` 下还没有 dictionary 域的 `OpSpec` | `fushi/lib/src/ops/ctl_dictionary_routes.dart:49-287`；`packages/fushi_cli/lib/src/ops/specs/` |

### 2.1 实测（大辞林 第四版，moopoint 转换版，已导入目录 `…/dictionaryResources/大辞林`）

用一次性脚本直接读 `key.index` + `blobs.bin`（`D:\temp-user\fushi-dicttest\work\browse-spec\dump_keys.py` / `probe_alias.py` / `size_est.py`）：

- `num_keys` 2,875,988；记录 3,957,851；多记录键 1,064,776；不同 glossary blob 2,871,418。
- 以 `:` 开头的键 4,185 条、去掉 ` (n/m)` 分页后 456 组（`:about`、`:appendix-kigo-01`… `:appendix-あ`…），全部是 `@@@LINK=` 别名，所以落在记录区尾部。
- 别名共享 blob 是常态：`きく【聞く・聴く】` 的 blob 被 8 个键共享（`キク【聞ク・聴ク】` `聞く` `聞ク` `聴く` `聴ク` `訊く` `訊ク`）；`:appendix-kigo-04` 与 2 个内部键共享。
- 键里混着资源内部键：`MONOKAKIDO:80:*` 811,571 条、`DAIJIRIN2.J: *` 4,267 条（后者含非法 UTF-8）。按硬约束不做特例，影响见风险 R3。
- 非 `:` 键 2,871,803 条：原始键 UTF-8 共 63.9 MB；折叠键（§3.2 规则的近似实现）共 57.3 MB，按 32 条一块前缀压缩后 13.3 MB。

## 3. 有序词头表 `headwords.index`

### 3.1 内容

每本「简单词典」（MDX / StarDict / DSL 都经 `SimpleEntryAccumulator`，记录形态相同，`importer.cpp:1270`）一个 sidecar 文件 `headwords.index`，和 `key.index` 同目录。它只做两件事：**按折叠键排好序的键表**，和**特殊键（`:` 开头）表**。记录本身、同名多记录、glossary 仍由 `key.index` + `blobs.bin` 负责，不复制。

- 主表：每个**不同的键**一行（不是每条记录一行），不含 `:` 开头的键。行号 `rank` 即翻阅里的位置。
- 特殊键表：`:` 开头的全部键，按原始字节序。付録分组在引擎里做（§4.5）。

### 3.2 折叠键（检索键）规则 `fold v3`

目的：让「前方一致」和首字分段符合直觉，且对任何语言的词典都是同一套规则（不按资源、不按词典名分支）。对原始键依次：

1. 非法 UTF-8 字节按 U+FFFD 参与折叠（显示与精确查找仍用原始字节）。
2. NFKC（全半角、兼容字统一）。复用 `text_processor.cpp:350` 的 `nfkc`（`utf8proc_map`，不用 NULLTERM 模式）。
3. Unicode 大小写折叠（`utf8proc` 的 CASEFOLD；现有 `to_lowercase`（`text_processor.cpp:196`）只覆盖拉丁 / 希腊 / 西里尔子集，不够）。
4. 去拉丁等文字的变音符，**保留**假名的浊点 / 半浊点与元音附标文字（天城文、泰文、高棉文……，`kSpellingMarkBlocks`）构词必需的 Mn（NFD 后删 Mn 类但跳过这两样，再 NFC；变体选择符 / IVS 也是 Mn，照删）。不能直接用 `UTF8PROC_STRIPMARK`：它会把「が」折成「か」。同一遍里删掉全部 **ASCII 非字母数字**（空白、标点、`$+<=>^`|~` 等符号、控制字符；全角 `＋` 经 NFKC 成 `+` 后同样删），判据是 `text_processor::mdx_strip_removes`，与 MDX `StripKey` 的比较形 `mdx_strip_key` 共用这一个函数。在合成与第 5 步之前删，删掉后两侧按「本来就没有它」处理（`ラ.ー` 同 `ラー`）。（v2 新增）
5. 片假名 → 平假名（复用 `text_processor.cpp:122` 的 `katakana_to_hiragana`，它把长音符折成前一假名的元音：`ラーメン` → `らあめん`，与国语辞典排列惯例一致）。
6. 删除空白与标点（Unicode Z\* / P\* 类：`【】（）・` 等非 ASCII 的在这一步删）。这与 MDict 头部 `StripKey=Yes` 的语义同向，也与 GoldenDict-ng 的折叠同向（GoldenDict-ng 的确切折叠步骤待确认）。
7. 结果为空（键里没有实字）时退回，两级：先对 `mdx_strip_key(key, 区分大小写)`（只删 ASCII 非字母数字）做第 1–3 步（`。!` → `。`，`（）` → `()`）；它也为空（键只由 ASCII 非字母数字组成，如 `+` `...` `$` `-`）时对整个键做第 1–3 步（`+` → `+`，`...` → `...`）。两种退回都置 `fold_fallback` 标志。

**纯符号词头的定义**：只由 ASCII 非字母数字组成的键（`+`、`...`、`-`）fold 保留原形，翻阅里各自独立、归「記号」段，完全一致只命中自己；它们的 MDict 比较形为空，StripKey 查词不对空形做匹配（查 `+` 只命中原样的 `+`，不连带 `...`）。

**与 StripKey 查词的不变式**：两键的 `mdx_strip_key` 相等且非空 ⇒ fold 相等（第 4 步删的正是它删的字符，第 7 步第一级退回走的就是它）。`query_stripped` 靠它按 fold 在 `headwords.index` 定位全部候选，再用 `mdx_strip_key` 逐个核对。

**v1 → v2（2026-12-12，拍板 mdx-symbol-headword-c-vs-cpp，BUG-6053）**：v1 只删 Z\* / P\*，ASCII 符号（S\*）与控制字符留着，于是声明 `StripKey` 的 MDX 里 `C` 与 `C++`（MDict 视为同一键）fold 不同，按 fold 定位候选时互相找不到。v2 让翻阅检索也忽略这些符号：用户可见的变化是翻阅里查 `C++` 的完全一致会同时列出 `C` / `C#` / `C++`（逐字节相等的排前），前方一致 `c+` 等同 `c`。存量 `headwords.index` 头部 `fold_version = 1`，新引擎当它不合法，由 §3.8 的维护流程（`ensure_headword_index`）逐本重建一次，重建后头部是 2、之后返回「已是最新」；重建完成前翻阅显示「索引未就绪」，StripKey 查词按原键匹配（与修复前相同）。

**v2 → v3（2026-12-31，#5827）**：第 4 步不再删元音附标文字的 Mn（v2 把 `हिन्दी` 折成 `हिनदी`、`मेरा` 折成 `मरा`）。其余文字的折叠结果与 v2 相同，存量索引同样逐本重建一次。

折叠规则固化成一个函数（建议 `text_processor::headword_fold`，导出给测试），版本号 `kHeadwordFoldVersion`（当前 2）写进文件头；规则一改就抬版本，旧文件全部失效重建（同 `redirect_glossary::kFlagCriterion` 的做法，`util/redirect_glossary.hpp:62-63`）。

显示键 = 原始键（从记录里读，见 §3.5）。

### 3.3 排序

主表按 `(fold 的 UTF-8 字节序, 原始键字节序)` 排序。UTF-8 字节序等于码点序，平假名区块的码点顺序就是五十音行序（清浊相邻：か が き ぎ…），所以前方一致是连续区间、首字分段是二分。

**不用 MDict 自己的键表顺序**：那个顺序取决于每本词典头部的 `KeyCaseSensitive` / `StripKey` 和编码，各本不同（大辞林的键表前几项是 `090きんゆう`、`090(ぜろきゅーぜろ)金融`、`090キンユウ`……），跨词典组合检索时无法统一；而且导入后别名被挪到了记录区尾部（§2），原顺序在已导入词典里本来就不完整。

已知偏差：码点序把清浊当一级差（`かき` < `がか`），而国语辞典是「清浊二级」（`がか` < `かき`）。两级键会让前方一致不再是连续区间，所以 v1 不做，见待决 D7。

### 3.4 同名多记录与别名

- **同名多记录**：主表一行对应一个键；该键的全部记录照旧经 `key.index` 的 offset 表取（记录顺序 = 记录偏移序 = 导入时到达顺序）。阅读区把同一键的全部记录依次全部展示（MDict 读者惯例）。
- **别名合并**：一个键的**全部**记录的 glossary blob 都已被另一个更早写入的键引用过，它就是别名（`@@@LINK=` 别名共享目标的 blob，`importer.cpp:1330-1350`；导入端普通条目先于别名写入，`mdx_reader.hpp:55-56`）。「更早」按记录偏移判，导入时与补建时同一判据。别名行在主表里带 `alias` 标志和 `canonical_rank`（它的第一个 blob 首次出现的那个键的 rank）。
  - 索引浏览、上一条 / 下一条：跳过别名行。
  - 检索结果：别名行换成它的规范行，并带「← 聞く」式的来源提示；同一规范行去重。这样搜 `聴く` 仍能落到 `きく【聞く・聴く】`。
  - 精确查找、`entry://`、查词卡片的桥：不经主表，直接 `key.index`，别名照常命中。
  - 合并与否是否给用户开关，见待决 D4（默认合并）。

### 3.5 显示键与检索键

- 检索键 = fold（存在索引里，前缀压缩）。
- 显示键 = 原始键，**不重复存**：每行存该键第一条记录的偏移，显示时从 `blobs.bin` 的记录头读（记录开头就是 `[u16 len][headword]`）。这省掉 64 MB 量级的重复字符串（§2.1）。

### 3.6 二进制布局（v1，小端）

```
[header 64B]
  magic "FUSHIHWI" | u32 format_version=1 | u32 fold_version（= kHeadwordFoldVersion，当前 2）
  u64 blobs_size           // 建它时的 blobs.bin / blobs3.bin 字节数（钉在那份记录文件上）
  u32 blobs_file           // 0 = blobs.bin，1 = blobs3.bin（key_index::blobs_file）；第 1 批实现时取代了原拟的 key_index_identity，理由见下
  u32 main_count | u32 special_count | u32 block_size=32
  u64 main_blocks_offset | u64 block_table_offset | u64 special_offset
[主表数据块]  每块 32 行，块首行存完整 fold，其余行：
  varint shared_prefix | varint suffix_len | suffix bytes
  varint first_record_offset | varint record_count | u8 flags(bit0 alias, bit1 fold_fallback) | [alias 时 varint canonical_rank]
[块表]  每块 { u64 块偏移, u32 块首 fold 在块里的长度, u32 本块之前的非别名行数 }，用于二分与分段计数
[特殊键表]  每项 { varint first_record_offset, varint record_count }，按原始键字节序
```

`rank` = 块号 × 32 + 块内序号。按大辞林估算：前缀压缩 fold 约 13 MB + 每行偏移 / 标志约 5–6 B ≈ 16 MB + 块表约 1 MB，合计约 30–35 MB（`key.index` 27 MB、`blobs.bin` 739 MB）。

**第 1 批实测**（2026-12-10，本机 MSVC Release，大辞林已导入目录）：`headwords.index` **33.07 MiB**（`key.index` 26 MiB、`blobs.bin` 705 MiB）。前方一致单次（每本取 50 行、计数扫至多 1000 行；冷 / 热平均）：`ねこ` 0.60 / 0.25 ms（600 条）、`か` 0.60 / 0.33 ms（1000+）、`a` 1.47 / 0.40 ms（1000+）、`きく` 0.53 / 0.30 ms（921）、`聞く` 0.23 / 0.06 ms、`ラーメン` 0.23 / 0.04 ms；完全一致 ≤ 0.02 ms；`sections` 1.4 ms（46 桶，`m` 桶 81.6 万行几乎全是 `MONOKAKIDO:80:*`，见 R3）；`window(±100)` 0.15 ms。工具：`native/fushidicts/benchmark/headword_bench.cpp`。

与上面草案布局的差异（实现为准）：
- 去掉 `key_index_identity`，改记 `blobs_file`。`dict_index::identity()` 含索引文件的 mtime，拷贝 / 恢复目录就会变，导入产物与补建产物也无法逐字节一致；而本表只引用记录偏移，记录文件（种类 + 大小）不变时偏移就不变——存量升级只换 `key.index` 不动记录，偏移照旧有效；升级改写成 `blobs3.bin` 时种类 / 大小都变，自然失效。
- 每行多存 `record_count`（varint，通常 1 字节）：候选 / 窗口每行要显示记录数，存下来省掉每行一次 `key.index` 探测。
- 块表每项多 `u32 本块之前的非别名行数`：`sections` 的「非别名行数」与相邻导航由它 O(log n + 32) 得到，不必线性扫。

### 3.7 写入时机：导入时生成

> **第 1 批实现偏差**：构建函数 `hash::headword_index::build(const dict_index&, path)` 直接读刚写好的 `key.index` + `blobs.bin`，导入时在 `finish_simple_dict` 写完 `key.index` 与 sidecar flag、**`records.data` 释放之后**调用（关掉 `blobs.bin` 写流后映射它）。理由：① 导入与补建是同一个函数、同一份输入，逐字节一致是构造保证而非测试碰运气；② 构建期内存（下文实测约 185 MiB）不再与 `records.data`（约 160 MB）叠加。代价是导入多读一遍刚写的记录区（页缓存命中）。下面三步的算法不变，只是输入来自索引枚举而非内存序列；别名的「更早」按记录偏移判，与输入顺序无关。主表同 fold 时按**首条记录偏移**排序（草案是按原始键字节序）：免去把 64 MB 原始键放进内存，且偏移序就是词典作者的键表顺序；「完全一致」把与查询词逐字节相等的原始键排前，在查询期做。

原草案：在 `finish_simple_dict` 里、`records.data` 被释放（`importer.cpp:2279`）之前：内存里正好有全部记录字节（含键与 blob 偏移）和记录偏移。由一个**唯一的构建函数**（建议 `hash/headword_index.{hpp,cpp}` 的 `build_headword_index`）消费「按记录偏移有序的 (record_offset, key, glossary_offset)」序列：

1. 顺序走一遍：用 blob → 首个键的表判别名；收集特殊键。
2. 对非特殊的不同键算 fold，写进一块连续 arena（不逐串分配），对 `(fold, key, first_record_offset)` 的下标数组排序。
3. 前缀压缩写出 `headwords.index.tmp`，落盘后改名提交（同 `upgrade.hpp` 的契约）。

内存峰值估算（大辞林）：fold arena 约 57 MB + 排序下标约 2.9 M × 16 B ≈ 46 MB + blob→键表约 2.9 M × 16 B ≈ 46 MB，约 150 MB，与导入本身的 `records.data`（约 40 B / 记录 × 4 M ≈ 160 MB）同量级、且在它之后释放。iOS 上是否需要外排序，用一条 `tests/import_memory_bound_test.cpp` 式的测试钉住。

**第 1 批实测**：大辞林补建峰值私有提交 **+185 MiB**（Windows `PeakPagefileUsage`，映射的文件页不计），约 47 B / 记录（396 万记录）。实现把每键状态压成 SoA（首记录偏移 8 B、记录数 / 规范键 / fold 起点 / rank 各 4 B、标志 1 B），每记录的 blob 引用 20 B 只在第一遍存在、第二遍读键折叠前释放。守卫 `tests/headword_index_memory_test.cpp`：子进程只跑补建（40.5 万记录实测 31.4 MiB，约 50 B / 记录 + 12 MiB 固定），预算 12 MiB + 80 B / 记录。185 MiB 是否需要在 iOS 上改分段排序 + 归并，留到第 2 批接维护服务时在真机上看（R1）。

`headwords.index` 写在完成标记之前、与 `term_rules.flag` / `redirect_glossary.flag` 同一位置（`importer.cpp:2292-2298`）。写失败不让导入失败：缺文件由 §3.8 补建。

### 3.8 已导入词典的补建：**不需要重导**

原始键字符串就在 `blobs.bin` 的每条 term 记录头里（§2），`dict_index::for_each_location` + `for_each_record_offset`（`dict_index.hpp:49-67`、`:103-114`）能枚举全部记录。补建 = 枚举全部记录 → 按记录偏移排序 → 喂给同一个 `build_headword_index`。别名判据也一样（记录偏移序里普通条目在前、别名在后），所以补建结果与新导入逐字节一致——这条做成 ctest 断言。

入口照 `ensure_redirect_glossary_flag`（`query.cpp:1127`）的模式：原生 `int ensure_headword_index(const std::string& dir)`（1 已建 / 0 已是最新 / 2 不是简单词典、不建 / -1 读不了或写不了；声明在 `fushidicts/headword_browser.hpp`），FFI `fushidicts_ensure_headword_index`，引擎侧新增 `_Maintenance.headwordIndex`，app 在 `DictionaryMaintenanceService`（`dictionary_maintenance_service.dart:98` 调用 `_migrateDictionaryRedirectFlags` 的同一处）首帧后逐本后台补建。补建期间该词典在翻阅里显示「正在建立索引」，查词不受影响。单本耗时实测：大辞林 **9.4–10.6 s**（本机桌面，热页缓存；其中 287 万次 fold 与两次排序是大头），移动端预计更慢，必须在后台 isolate。

**唯一不能补建的是「关于」**：MDX 头部 `Description` 现在没存（`mdx_reader.cpp:255` 起只取了四个属性），导入后源 `.mdx` 也不保留。新导入起把 `Description` 解出（HTML 实体按 MDict 惯例反转义）写成 `description.html`；存量词典的「关于」显示「重新导入词典后可见」。是否提示用户重导见待决 D5。

### 3.9 版本与升级

- `headwords.index` 是可选 sidecar，**不进导入完成标记**（`util/dict_marker.hpp` 的 `.fushidicts_3` 阶梯不动）：旧引擎不认它、照常加载；新引擎读到它不合法（magic / 版本 / fold_version / blobs_size 不符）就当没有，交给 §3.8 重建。
- 格式或折叠规则改了只抬 header 里的版本号，不动 marker、不要求重导。
- 后方一致的反向表（§4.2）是另一个文件 `headwords_suffix.index`，同一套 header 与失效规则，单独一批引入，不改 v1 主文件。

## 4. 引擎 API（C++）

新类 `HeadwordBrowser`（`fushidicts_include/fushidicts/headword_browser.hpp`，新增）挂在 `DictionaryQuery` 上，按词典名惰性映射 `headwords.index`（`memory::map_rd_shared`，加锁一次），复用已装载词典的 `dict_index` 与 glossary 解压（`DictionaryQuery::decompress_glossary`，`query.hpp:234`）。只对 term 词典、且目录里有合法 `headwords.index` 的生效；其余返回「不可翻阅」状态码。

```cpp
enum class HeadwordMatch : int32_t { Prefix = 0, Exact = 1, Suffix = 2, Contains = 3 };
struct HeadwordRow { std::string key; uint32_t rank; uint32_t canonical_rank /*0xFFFFFFFF=非别名*/;
                     uint16_t record_count; uint8_t flags; std::string via_alias; };
struct HeadwordGroup { std::string dict_name; uint32_t total; bool total_capped; std::vector<HeadwordRow> rows; };
enum class HeadwordIndexState : int32_t { Ready, Missing, Unsupported };

std::vector<HeadwordGroup> search(std::string_view query, HeadwordMatch, std::span<const std::string> dicts,
                                  uint32_t rows_per_dict, const CancelFlag*) const;
std::vector<HeadwordRow> window(const std::string& dict, uint32_t center_rank, uint32_t before, uint32_t after) const;
std::optional<uint32_t> locate(const std::string& dict, std::string_view key) const;   // 别名返回 canonical
std::vector<HeadwordSection> sections(const std::string& dict) const;
std::vector<SpecialKeyGroup> special_keys(const std::string& dict) const;
std::vector<std::string> records(const std::string& dict, std::string_view key) const;  // 全部记录的 glossary
HeadwordIndexState state(const std::string& dict) const;
```

### 4.1 前方 / 完全一致（第 1 批）

对查询词做同一 fold；块表二分找下界，块内顺序解码。前方一致 = `[lower_bound(q), lower_bound(q 的后继))`；完全一致 = fold 相等的区间（再把原始键与查询词逐字节相等的排前）。单本 O(log n + 输出)，毫秒内。

计数：区间行数是 O(1) 得到的「原始键数」，但显示的是别名合并后的条目数——在区间里最多扫 1,000 行算去重后的数，超过显示「1000+」（`total_capped`）。

### 4.2 后方一致（第 3 批）

需要反向表：每行 fold 的码点逆序串 → 主表 rank，同样排序 + 前缀压缩，存 `headwords_suffix.index`。体积与主表同量级（大辞林估 30 MB 级），构建时机与补建同主表。查询同前方一致。

### 4.3 部分一致（第 3 批）

v1 用线性扫描：顺序解码全部块的 fold，`memmem` 找子串，每块检查一次取消标志，每本最多收 500 行。大辞林要解码约 57 MB 的 fold，桌面预估几十到一百多毫秒、移动端更慢（待实测）。UI 侧输入防抖 + 同一通道新请求取消旧请求。若实测不可接受再上 n-gram 索引（体积大，另行拍板）。

### 4.4 相邻词条与按首字分段（第 1 批）

- 上一条 / 下一条 = `window(dict, rank, 1, 1)`，跳过别名行。阅读区底部按钮与手机左右滑都走它；列表滚动按块取窗口（一次 64–200 行），不逐行跨 FFI。
- `sections(dict)`：按 fold 首码点分桶，返回 `{bucket, start_rank, count}`。分桶规则通用：平假名按五十音行（行首码点表 あ か さ た な は ま や ら わ 写成常量，是 Unicode 平假名区块的固定划分，不针对任何资源）、拉丁字母 a–z、数字、其余按 Unicode 文字（汉字、谚文、西里尔……）各一桶、剩下的进「記号」。UI 按词典语言（`Dictionary` 的 `languageOverride` / `sourceLanguage`，`dictionary.dart:170`、`:185-196`）决定画五十音网格、A–Z 还是文字分桶；空桶不画。

### 4.5 特殊键（付録）枚举（第 2 批）

`special_keys(dict)`：把 `:` 开头的键按「去掉开头 `:` 和末尾 ` (n/m)`」分组，组内按 n 排序，组间按原始字节序。显示名 = 组名（`appendix-kigo-01` 这类英文 slug 原样显示，不去猜标题；是否改用正文第一个标题见待决 D3）。翻阅某组时上一页 / 下一页在组内的 n 之间走（设计稿「季語 冬（2）›」）。「关于」= `description.html`（§3.8），不在时不显示该行。`:about` 等键与其它特殊键一视同仁地列出，不认任何特定名字。

### 4.6 按 key 取全部记录（第 1 批）

`records(dict, key)`：`key.index` 精确定位，按记录偏移序返回全部记录的 glossary（解压后的 HTML）。别名键返回的就是目标内容（共享 blob）。

### 4.7 多词典组合检索

`search` 一次收一组词典名，按调用方给的顺序逐本做（每本独立、可在原生里并行，取消标志共享），返回按词典分组的结果，每组带计数。「词典组」= 当前查词语言下可见的、可翻阅的词典（与 `DictionarySelection`（`packages/fushi_dictionary/lib/src/lookup/dictionary_selection.dart`）同源的可见性 + 顺序），不新建分组实体；用户自定义分组见待决 D2。

### 4.8 全文检索（第 5 批，方案待拍板）

方案 A（先做）：后台扫描作业。逐本遍历不同的 glossary blob（大辞林约 287 万个、压缩 739 MB），解压 → 去标签 → 同一 fold → 子串匹配，结果流式回传、可取消、带进度。预估大词典单本十几秒到几十秒（待实测），适合「点了才跑」的全文分栏，不适合边输边搜。
方案 B：导入后后台建倒排索引（CJK 用二元组、拉丁用词），查询亚秒级，但磁盘占用可能到释义文本的三到五成、构建分钟级。
方案 C：照 GoldenDict-ng 用 Xapian——许可证与五端打包成本待确认，不推荐。
建议先 A，A 的实测不可接受再评估 B（待决 D10）。

### 4.9 取消

`CancelFlag` 是原生侧的原子标志，由 FFI 句柄持有、按通道（检索 / 部分一致 / 全文）各一个；Dart 发新请求时先置旧标志。与现有查词「同通道新请求取代旧请求」（`FushiLookupOutcome.superseded`，`background_lookup.dart:175`）同一语义。

## 5. FFI 与 Dart 层

### 5.1 FFI（`native/fushidicts/fushidicts_ffi.cpp`）

全部经 `ffi_guard` / `ffi_guard_or`（守卫 `tests/ffi_guard_coverage_test.cpp` 会扫），整批返回、不逐行跨边界：

| 导出 | 说明 |
|---|---|
| `fushidicts_headword_search(handle, query, match, const char** dicts, n, rows_per_dict, channel)` → `FfiHeadwordGroups` | §4.1–4.3、4.7 |
| `fushidicts_headword_window(handle, dict, rank, before, after)` → `FfiHeadwordRows` | 列表窗口 / 相邻 |
| `fushidicts_headword_locate(handle, dict, key)` → `int64`（-1 无） | 桥、书签、历史定位 |
| `fushidicts_headword_sections(handle, dict)` → `FfiHeadwordSections` | §4.4 |
| `fushidicts_headword_special_keys(handle, dict)` → `FfiSpecialKeyGroups` | §4.5 |
| `fushidicts_headword_records(handle, dict, key)` → `FfiHeadwordRecords` | §4.6 |
| `fushidicts_headword_state(handle, dict)` → `int32` | §4 状态 |
| `fushidicts_headword_cancel(handle, channel)` | §4.9 |
| `fushidicts_ensure_headword_index(dir)` → `int32`（不需要句柄） | §3.8 |
| 各自的 `fushidicts_free_*` | |

### 5.2 `packages/fushi_dictionary`

- `lib/src/ffi/fushidicts_ffi_bindings.dart`：上述 struct 与绑定。
- `lib/src/engine/engine_isolate.dart`：新增 `_ContentCmd` 子类 `_CmdHeadwordSearch` / `_CmdHeadwordWindow` / `_CmdHeadwordLocate` / `_CmdHeadwordSections` / `_CmdHeadwordSpecialKeys` / `_CmdHeadwordRecords`（读引擎内容，自动先装完待装集合，`engine_isolate.dart:66-75` 的类型保证）；`_Maintenance` 加 `headwordIndex`（`:58`）。
- `lib/src/engine/fushidicts.dart`：静态门面 `FushiDicts.headwordSearch(...)`、`headwordWindow`、`headwordLocate`、`headwordSections`、`headwordSpecialKeys`、`headwordRecords`、`ensureHeadwordIndexes(dirs)`（照 `ensureRedirectFlags`，`fushidicts.dart:575`，同一借用账本与映射释放作用域规则）。
- 新模型文件 `lib/src/engine/headword_models.dart`：`HeadwordMatch`、`HeadwordRow`、`HeadwordGroup`、`HeadwordSection`、`SpecialKeyGroup`（全部可跨 isolate 发送）。
- 单测：`test/headword_browse_native_test.dart`（真原生库，造小 MDX → 导入 → 检索 / 窗口 / 分段 / 特殊键 / 多记录 / 别名）。

### 5.3 app 侧

- 仓库层：新 `fushi/lib/src/dictionary/dict_browse/dict_browse_repository.dart`：书签 / 历史读写（§7.3）；不缓存键表（键表状态在原生侧）。
- 维护：`DictionaryMaintenanceService` 首帧后补建索引（§3.8）。
- 远端查词 / 瘦客户端（查词走对端时）：翻阅只对本机词典可用，对端翻阅见待决 D11。

## 6. 阅读视图

### 6.1 复用 `DictionaryPopupWebView`，加「整条阅读」呈现

推荐复用同一套 popup.html / popup.js 与 `DictionaryPopupWebView`，新增一个呈现参数（如 `presentation: article`），而不是另写一个 WebView 页面。理由：词典 CSS 作用域（`styles.css` 内联 + 作用域化）、`dictmedia` 媒体通道、发音、ruby 处理、划词 → 查词弹窗、制卡桥都已在这条链上，另写一套就会出现第二份媒体 / CSS / 选区实现。

- 输入：把 `records(dict, key)` 的每条记录造成一个 `DictionaryEntry`（`dictionaryName` = 词典真名、`word` = 原始键、`reading` = 空），经 `LookupDocument.fromEntries`（`lookup_document.dart:211`）造 `DictionarySearchResult`（`dictionary_search_result.dart`）。MDX 释义在 `DictionaryEntry.meaning` 里的编码形态要与查词路径逐字一致——实现前读 `background_lookup.dart` 里 simple dict 结果的转换，待确认。
- `article` 呈现在 popup.js 里的差异：不画词头卡片头和词典折叠（词典标识 + 词头在 Flutter 工具栏里画）；不分页加载；字号走工具栏「Aa」（独立于查词弹窗字号，偏好见 §7.4）；提供「词条内目录」= 收集正文里带 `id` 的标题 / 锚点生成目录（通用，不认特定 class 名，取不到就隐藏按钮）。
- 划词：照旧 `onTextSelected` → 现有查词弹窗（设计稿要求），弹窗里多一个「翻到这条」动作 = 在当前翻阅词典组里 `locate` 该词。
- 制卡：工具栏「＋ 制卡」走现有 `onMineEntry` 字段链；字段来源与查词卡片同一份 `DictionaryEntry`。

### 6.2 `entry://` 在翻阅里的路由

翻阅里点链接时 JS 回传**原始 href**（新消息，现有 `onLinkClick` 只带可见文字，`dictionary_popup_webview.dart:545`），Dart 侧解析：

1. `entry://#id` / `#id`：页内锚点（现有 `popup.js:11724` 逻辑不变）。
2. `entry://X`、`entry://X#id`、`bword://X`：百分号解码得到 X；先在**当前词典** `locate(X)`，命中就把当前阅读换成 (词典, X)，压入阅读区的后退栈，有 `#id` 渲染后滚到锚点。
3. 当前词典没有 X：在当前词典组里做完全一致检索，唯一命中直接打开，多个命中进候选列表。
4. 都没有：退回现有行为（用可见文字弹查词弹窗）。

GoldenDict-ng 对 `entry://` 是否限定在当前词典待确认；上面的顺序是「先本词典」，与 MDict 作者写链接时的意图一致。查词弹窗里的 `entry://` 是否也改用 href（同一个解析器）见待决 D6。

### 6.3 竖排

- 判据：MDict 规范里没有「竖排词典」标志，不做自动探测（styles.css 里出现 `writing-mode: vertical-rl` 不能说明整本竖排：大辞林的 styles.css 里横竖规则都有）。改为**每本词典的用户设置**「按竖排显示」（工具栏「縦」按钮切换并记住），总开关是偏好「竖排词典按竖排显示」（设计稿 ④-②），关掉时一律横排。每本词典的设置存哪见 §7.3 / 待决 D12。 **（2026-12-24 改）**：词典自己声明了方向的（物書堂转换版 `settings.ini` 的 `direction`）按声明，不给逐本切换；没有声明的仍不猜。
- 实现：`article` 呈现给正文根容器 `writing-mode: vertical-rl; height: 100%`，横向滚动；滚轮 / 方向键 / 翻页键按视口宽横向翻页（右 → 左）。竖排下 RTL 横向滚动的 `scrollLeft` 正负号在 Chromium 与 WebKit 上口径不同（待确认），翻页逻辑只用 `scrollBy` + 读 `scrollWidth`，并必须 `ssh mac` 在 WKWebView 真机验证（本机 Playwright WebKit 不算数）。
- 手机竖排时左右滑与横向滚动冲突：竖排下左右滑只滚动，上一条 / 下一条只走底部按钮。

## 7. 页面结构与状态

### 7.1 模式切换的位置

在 `HomeDictionaryPage`（`home_dictionary_page.dart`）里加页内状态 `DictionaryPageMode { lookup, browse }`：

- **宽屏**（`_isWideLayout` 为真，`:847`）：页头放模式开关（单选 → `adaptiveSegmentedButton`，CLAUDE.md UI 规则），`browse` 时 `_buildContentLayout`（`:969`）整块换成新的翻阅三栏组件 `DictBrowseWideView`（新文件 `fushi/lib/src/pages/implementations/dict_browse/`）：左栏功能入口（索引 / 检索 / 书签 / 历史 + 底部词典组）、中栏、右栏阅读区。切到翻阅时把搜索框里的词带过去（设计稿 ①「切到翻阅时把当前词带过去」）。
- **窄屏**：不放开关。偏好「打开词典页时：查词 / 翻阅」决定词典 tab 的根内容；翻阅候选页、词条页是推入的路由（带转场），返回键回上一层。查词卡片的「翻阅 ↗」在查词根页上推入同样两层。
- `HomeDictionaryPage` 已经 3,049 行：翻阅的全部 UI 与状态放在 `dict_browse/` 目录，`HomeDictionaryPage` 只负责模式状态与把搜索词交接过去，不往里塞翻阅逻辑。
- 动效：列表与分组候选用 `FushiEntranceScope` + `fushiStaggeredItemBuilder`；侧栏入口 / 五十音格子 / 候选行 `FushiPressScale` / `FushiHoverLift`；模式切换与左右翻页过渡时长只取 `fushiMotionDuration`。组件一律走公共组件（M3E / Cupertino 两套），不用裸 `IconButton` / `ListTile`。
- 翻阅页的状态（当前词典、当前 rank、阅读后退栈、检索词与匹配方式、当前分栏）放在一个 `ChangeNotifier` 控制器里，生命周期跟词典 tab（tab 保活时保留）；不持有任何键表镜像，所有列表数据按窗口向引擎取。

### 7.2 桥（查词结果 → 翻阅）

- MDX 卡片头部「在 X 中翻阅 ↗」：带（词典名, 命中的键）进翻阅，`locate` 后定位；别名落到规范行。卡片头部是 popup.js 画的，需要新的 JS → Dart 消息（带词典名与键）。
- 卡片底部「本词典还有 N 个候选」：查词结果渲染**之后**单独发一次 `headwordSearch(命中的键, Prefix, [这几本 MDX], 3)`，结果再推给页面，绝不拖慢查词本身。候选去掉当前卡片已展示的规范行。只对 `headwordState == Ready` 的词典显示。用读音扩充候选（设计稿里「きく【菊】」那种同读音候选）需要额外的读音来源，MDX 没有通用读音字段，见待决 D13。

### 7.3 书签 / 历史存储（涉及 DB schema，需拍板）

翻阅历史 ≠ 现有查词历史：后者存整份查词结果 JSON（`tables.dart:520-525`），前者只是「打开过哪本词典的哪个键」。书签同理与「收藏词」（`FavoriteWords`，`tables.dart:1062`，为制卡而存 expression/reading/glossary）语义不同。不复用偏好 JSON（`favorite_sentences` 就是因为偏好 JSON 太慢才搬进表的，`tables.dart:1104-1111`）。

提议 schema v188（只建新表，存量零迁移）：

```dart
// dict_browse_bookmarks
class DictBrowseBookmarks extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get dictionaryName => text()();   // 词典真名（Dictionary.name，不是显示名）
  TextColumn get headword => text()();         // 原始键
  IntColumn get recordOrdinal => integer().withDefault(const Constant(0))(); // 同名多记录时第几条；0 = 整键
  TextColumn get note => text().withDefault(const Constant(''))();
  IntColumn get createdAt => integer()();
  @override List<Set<Column>> get uniqueKeys => [{dictionaryName, headword, recordOrdinal}];
}
// dict_browse_history（最近打开流，按 openedAt 截断到 500 条）
class DictBrowseHistory extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get dictionaryName => text()();
  TextColumn get headword => text()();
  IntColumn get openedAt => integer()();
}
```

- 不存 rank（索引重建后会变），打开时 `locate`。词典被删 / 改名（真名不变，显示名在 `displayName`）时行保留，打开时提示「词典不在了」。
- 每本词典「按竖排显示」：建议同批在 `DictionaryMetadata` 加 `browseVertical` 布尔列（用户设置，与 `languageOverride` 同走 `preservedSettings` 继承，`tables.dart:427-436` 的理由同样适用），或改用动态偏好键族 `dict_browse_vertical_<真名>`（无 schema 变更但删词典会残留键）。二选一见待决 D12。
- 同步 / 备份：建议进备份、不进跨设备同步（词典名在不同设备上未必对应同一本），见待决 D14。

### 7.4 偏好键（`app_pref_keys.dart` 登记 + `preferences_repository.dart` 读写 + 设置 schema）

| 键 | 类型 / 默认 | 说明 |
|---|---|---|
| `dict_browse_open_mode` | 枚举串 `lookup` / `browse`，默认 `lookup` | 手机「打开词典页时」。宽屏不读它（设计稿 ④-②）；宽屏要不要记住上次模式见待决 D15 |
| `dict_browse_default_dictionary` | 字符串，默认空（= 词典顺序里第一本可翻阅的） | 「默认词典」 |
| `dict_browse_match_mode` | 枚举串 `prefix`/`exact`/`suffix`/`contains`/`pattern`，默认 `prefix` | 记住上次匹配方式 |
| `dict_browse_font_scale` | double，默认 1.0 | 阅读区字号 |
| `dict_browse_merge_aliases` | bool，默认 true | 仅当待决 D4 决定给开关时才加 |

设置项放进 `settings_schema_lookup.dart` 的词典相关目的地（新增分节「翻阅」），用 `SettingsSegmentedItem` / `SettingsSwitchItem`（`settings_destination.dart:742`、`:672`），这样 CLI 设置面自动派生。

### 7.5 物書堂式的顶部与底部（2026-12-24 用户要求）

用户拿物書堂 iPhone 版对照后要求补齐：顶部词典分类、底部匹配方式 + 检索范围、竖排词典默认竖排、检索占位不再出现。

- **分类**（取代「日语 · N 本」词典组，D2）：专门辞书按书名（汉字 / 古语 / 发音 / 语法 / 类语・搭配 / 惯用语），命中不止一类的合订本不算；其余按语言，词典元数据优先、没有才看书名，不分方向（英和・和英同一类）；认不出的进「其他」，另有「全部」。默认是第一本可见词典那一类，会话内记住。窄屏是顶部横向滚动的分段，宽屏在左栏。唯一实现 `DictBrowseGroups.categoryOf`。
- **检索范围**：词头，或词典自带的一栏（惯用语 / 例句 / 汉字 / 搭配 / 释义 / 分类 / 全文 / 复合词）。只列当前分类里有词典支持的；切到没有这一栏的分类时退回词头。结果行是命中的那一句，副标题是所属词头，点开滚到那一句；同一词条里换句只滚动、不重载。
  - 数据来自词典自带的索引：物書堂 MDX 媒体库里的 `monokakido-search/`（见 `scope_sources.cpp`）。导入时写成 `search_scopes.index`，存量词典启动期补建。
- **竖排声明**：存进词典目录，`headwordTraits` 一次给出分栏与方向。
- **检索占位**：物書堂 MDX 里约九成的键只是一张「打开自带检索网页」的占位。导入时按它自带的索引换成指向词条的别名（あい → 愛 / 藍 / 合い…十一条，按词典的先后），内部列表页与正文开头的 ⌕ 按钮不导入；只指向附录页的内部编号不进词条列表。已导入的词典要重新导入才生效。
- **结果跳转列**：三本以上有结果时，右侧每本一块小方标，点了跳到那一组。

## 8. 操作目录（OpSpec）

按「按类解决」：翻阅给出的能力（按键表检索、取整条词条、在 app 里打开某词条）在 CLI / AI 助手 / 互联上也该有，且只声明一次。词典域还没有 `OpSpec` 文件，新建 `packages/fushi_cli/lib/src/ops/specs/dictionary_ops.dart`，实现 `bind` 在 `fushi/lib/src/ops/ctl_dictionary_routes.dart`（旧的手写 `CtlRoute` 不动、只减不增，`op_catalog_ratchet_guard_test.dart`）：

| id | method / pattern | 风险 | 参数 | 说明 |
|---|---|---|---|---|
| `dictionary.headwords.search` | GET `/api/admin/dictionaries/headwords` | read | `query`(必填) `match`(枚举) `dictionaries`(可选名单) `limit` | 按词典分组的候选 + 计数 |
| `dictionary.article.get` | GET `/api/admin/dictionaries/article` | read | `dictionary`(必填) `headword`(必填) `maxChars` | 全部记录的纯文本（去标签）/ 可选 HTML |
| `dictionary.browse.open` | POST `/api/admin/dictionaries/browse/open` | 待确认 | `dictionary` `headword` | 让 app 进翻阅并定位；不改用户数据，但属于 UI 控制类操作，现有同类（阅读器翻页，`ctl_reader_routes.dart:25`、`:40`）还是旧路径，风险档位与是否要做见待决 D16 |

前两个是纯读操作，第 2 批就能接；无头服务端（`packages/fushi_server`）是否同步 bind 记入 `docs/agent/server-parity-gaps.md`。

> **服务端（2026-12-19）**：两个只读操作的实现挪进 engine（`packages/fushi_engine/lib/dictionary/dictionary_browse_ops.dart`），app 与无头服务端各按挂载面 bind（服务端 id 带 `server.` 前缀，`DictionaryBrowseOpMount`）；两端都用活动配置的隐藏前缀过滤搜索，取词条缺索引回 409 headword_index_not_ready。启动期补建键表与 redirect / 样式表标记补写收成 engine 的 `runDictionaryStartupBackfills`，两个宿主共用，键表那一步跟随共用的 `kDictBrowseFeatureEnabled`。

## 9. 分批计划

每批独立可合、自带验证。原生批次的 ctest 用 `tests/CMakeLists.txt` 的 `add_fushi_test`；Dart 测试按 CLAUDE.md 定向跑（`dart tool/heavy.dart -- flutter test <文件> --no-pub`），判绿看退出码 + 实际执行数。

**第 0 批（前提）**：BUG-6044（同名多记录 / `@@@LINK=` 一对多）合入 `develop`。

**第 1 批：原生键表索引 + 前方 / 完全一致 + 相邻 + 分段 + 取记录**
- `text_processor::headword_fold`、`hash/headword_index.{hpp,cpp}`（构建 / 读取）、导入时写出、`ensure_headword_index` 补建、`HeadwordBrowser` 的 Prefix / Exact / window / locate / sections / records、FFI + 守卫。
- 验收：ctest 覆盖 ① fold 规则表（全半角、大小写、片→平、长音、浊点保留、拉丁变音、纯标点回退、非法 UTF-8）② 造 MDX（含同名多记录、`@@@LINK=` 别名、`:` 特殊键）导入后前方 / 完全一致结果与顺序 ③ 别名合并与 `canonical_rank` ④ 补建产物与导入产物逐字节相同 ⑤ header 失效（改 blobs 大小 / 版本）后 `ensure` 重建 ⑥ 内存上限测试（`import_memory_bound_test` 式）。另在本机对大辞林实测：索引体积、构建耗时、前方一致单次耗时，写进本 spec §3.6 / §3.7。

**第 2 批：Dart 引擎面 + 维护补建 + 特殊键 / 关于 + 只读 OpSpec**
- `fushi_dictionary` 命令 / 门面 / 模型；`DictionaryMaintenanceService` 首帧后补建；`special_keys`、`description.html`（导入写出）；`dictionary.headwords.search` / `dictionary.article.get`。
- 验收：`headword_browse_native_test.dart` 走真原生库全链路；OpSpec 目录快照测试（`op_catalog_wire_snapshot_test.dart`）更新；`fushi_cli` 调两个只读操作的测试。

> **第 2 批实现偏差**
>
> - **取消提前到本批，并改了形态**：草案是「句柄上的取消标志」。实际是进程全局、按通道的票据表：`int64 fushidicts_headword_cancel(int32 channel)` 不要句柄，作废该通道此前发出的全部检索并返回下一次检索的票据；`fushidicts_headword_search(..., channel, ticket)` 在块边界查「通道下限 > 票据」即提前结束，返回 `cancelled = 1`（Dart 侧 `HeadwordSearchResult.superseded`）。理由：引擎 isolate 串行执行命令，取消如果也走引擎 isolate，只能排在它要取消的那次检索后面；所以宿主 isolate 按需解析这一个导出直接调（`FushiDicts.headwordCancel`），`headwordSearch(channel:)` 发出前自动领票。通道：`HeadwordSearchChannel.browse = 0`、`lookupBridge = 1`，`< 0` 不可取消。第 3 批的后方 / 部分一致沿用这套，不再另做。
> - **隐藏前缀（D17 已定）**：每本词典一组「隐藏以这些前缀开头的键」，按**原始键的字节前缀、区分大小写**匹配（不按 fold：fold 会删标点、片→平，`MONOKAKIDO:` 这种内部键前缀经 fold 变成 `monokakido`，会误藏正文词条）。只是查询参数（检索每本一组、其余调用一组），不改 `headwords.index`、不触发重建。排除范围：检索结果、窗口（上一条 / 下一条）、分段计数、付録；不影响按键取释义（查词、`entry://`、`dictionary.article.get`）。实现：每个已装载索引按（规范化后的前缀表）缓存最多 4 份隐藏集（隐藏位图 + 每块可见行前缀和）；候选区间用前缀的 fold 截掉末码点后的前方一致区间缩小（fold 回退 / 为空时整表扫），区间内逐行比原始键。规范行被藏而别名没藏时，记录偏移最早的那个别名顶替成规范行（显示为非别名，其余别名指向它）——这一步要解码整张表，只在确有被藏的非别名行时做。`locate` 对本身被藏的键仍给它的 rank（从它开窗口落到其后第一个可见行）。大辞林实测（`--hide MONOKAKIDO:`，本机 Release）：首次建隐藏集 159 ms（m 桶 815,504 → 3,933），之后分段 0.2 ms、前方一致 0.15–0.25 ms、窗口 0.05 ms，与不隐藏同一量级。偏好键 `dict_browse_hidden_key_prefixes`（`{词典名: [前缀]}` JSON，随 Profile，默认空、不内置任何前缀），设置界面在第 4 批。
> - **`special_keys` 分组**：组名 = 去掉开头 `:` 与结尾 ` (n/m)`（ASCII 数字）后的键；组间按组名字节序，组内按页号再按键。没有页号后缀的键自成一组、页号 0。
> - **关于**：头部 `Description` 解**一层** XML 实体（`&lt; &gt; &amp; &quot; &apos; &#NN; &#xHH;`，未知实体原样保留）后写 `description.html`；空白、或 MdxBuilder 的占位文本（`Paste the description of this product in HTML source code format here`）当作没有。重新导入先删旧文件。读取 `FushiDicts.headwordDescription(词典)`，无则 null。
> - **门面多了两个**：`headwordDescription`、`headwordStates`（ready / missing / unsupported，翻阅页据此显示「正在建立索引」）。`ensureHeadwordIndexes` 对非简单词典（Yomitan 等）看 `index.json` 就返回 `unsupported`，所以维护服务对全部释义词典调用也几乎零成本。
> - **OpSpec 的 `dictionaries` 参数经 GET**：query 只能是单个字符串，多本词典用换行连成一个值（`DictionaryOps.dictionariesSeparator`；词典名是目录名，不含换行），实现对每一项再按换行切。模型 / 进程内调用照常传数组。`dictionary.headwords.search` 按用户配置的隐藏前缀过滤；`dictionary.article.get` 不受隐藏影响，纯文本经 `webKnowledgeHtmlToText`，`maxChars` 是全部记录合计。

**第 3 批：后方一致 + 部分一致 + 取消**
- `headwords_suffix.index`、Contains 线性扫描、取消标志、通道取代。
- 验收：ctest 覆盖后方 / 部分一致正确性与取消（置标志后在一个块内返回）；大辞林实测部分一致耗时（桌面 / Android 真机各一次）记进 spec。

> **第 3 批实施记录（2026-12-24，用户拍板「附录识别、后方 / 部分 / 模式检索」一起做；书签 / 历史、全文检索、手写不做）**。与上文草案不同处以这里为准：
>
> - **`headwords.index` 升到格式 2**（旧文件按版本号失效，启动维护自动重建）。
> - **付録不再只认 `:`**（§4.5）：判据在 `hash/appendix_keys.hpp`，只看通用写法。`:` 开头、「…（付録）」「付録（目次）」只进付録表；「凡例」「索引」这类光秃秃的书名件名，要自己有内容且明显长于一般词条（≥ 全书平均 4 倍）才算，并同时留在词条列表里（它也可能是词头）。同一页的几个别名键只留一个；目录页排最前，其余按词典文件里的先后。付録多于 8 组时界面先折叠，只露目录页。D3 仍是「用键名」。
> - **补建遇到导入不再整轮放弃**：被正在进行的导入 / 删除推迟的几本，等它结束后接着建。
> - **整条阅读的底色**：词典给整页铺的、与界面同明暗的中性底色去掉，用界面自己的底；词条里的色块不动。
> - **D8 定为不做**（先按「做」实现，用户看过试用版后当天改定）：Yomitan 词典不进翻阅。判据是目录里 `index.json` 的 `revision`：Yomitan 词典一定有值，MDX / StarDict / DSL 导入时留空。不可翻阅的不建 `headwords.index`，以前留下的索引也不认，`headwordStates` 回 `unsupported`。
> - **没有反向表 `headwords_suffix.index`**：后方 / 部分一致与通配都扫折叠键表，多本并行（最多 4 线程）。本机实测 96 本、共 295 MB 键表：后方一致 0.56 s、部分一致 0.52 s、`*ねこ*` 0.86 s；逐块检查取消票据。Android 真机未测。
> - **后方一致与通配按「一种写法」看**：键里括着几种写法的（「ねこ【猫】」）逐段各自判断，否则「ねこ」结尾找不到它。
> - **通配**：`*` 任意多个字、`?` 一个字（全角同义）。带 `*` 的查询在哪种方式里都按通配走；`?` 只在选了通配时才算（整句问话会贴进来）。
> - **补建成本**：96 本一次补建约 57 s、295 MB（词典本体 3.6 GB），后台逐本做，只在升级后第一次启动发生。

**第 4 批：翻阅 UI（宽屏三栏 + 窄屏推入页 + 设置偏好 + 桥）**
- `dict_browse/` 组件、`HomeDictionaryPage` 模式状态、`DictionaryPopupWebView` 的 `article` 呈现、`entry://` 解析器、竖排、桥（卡片头 / 底）、偏好与设置项、i18n（`dart fushi/tool/i18n_sync.dart --add ...`，前缀 `dict_browse_`）。
- 验收：widget 测试（模式切换、窄屏路由、分组候选、相邻导航）；JS 行为测试（`entry://` 各形态、`article` 呈现、竖排翻页）；Windows itest 录制一次完整路径（查词 → 「在大辞林中翻阅」→ 候选 → 上一条 / 下一条 → `entry://` 跳转 → 划词弹窗 → 付録），`fushi/tool/run_windows_itest.ps1`，焦点驱动；竖排在 `ssh mac` 的真 app / WKWebView 上截图验证，Android 真机验证左右滑。

> **第 4 批实现偏差**
>
> - **D12（每本词典「竖排」存哪）——已定（2026-12-11 用户确认）**：没有加 `DictionaryMetadata` 列，存成偏好名单 `dict_browse_vertical_dictionaries`（真名的 JSON 数组，随 Profile）。理由：本批不动 schema，书签 / 历史那次 schema 升级（第 5 批）若定为新列，届时从这份名单迁过去。草案担心的「删词典残留」已处理：删除词典（单本 `deleteDictionary` / 全部 `deleteDictionaries`）时 `PreferencesRepository.forgetDictBrowseDictionaries` 一并清掉该词典的竖排名单项、隐藏前缀与「默认词典」。
> - **排向不给切换——2026-12-24 用户改定**：为横排排的版硬转竖排（或反过来）不少词典会整页显示不出来，阅读区只按词典自己声明的排向（`settings.ini` 的 `direction`）呈现；总开关、每本词典的开关与工具栏按钮都删掉，本节 D12 及 7.3 / 7.4 里的竖排设置作废。旧版已设成竖排的词典由启动时的 `carryOverVerticalDictionaries` 按旧名单 `dict_browse_vertical_dictionaries` 补上竖排标记（总开关关着的不补），不用重新导入；两个旧键只留作这一步的输入。
> - **匹配方式只做两档**：第 3 批起是五档（见上），偏好 `dict_browse_match_mode` 存枚举名。
> - **书签 / 历史未做**：侧栏不画入口（不放假的「即将推出」），`DictBrowseSidebar.extraEntries` 留位，属第 5 批。
> - **「翻到这条」**做成查词弹窗卡头的「在 X 中翻阅 ↗」（与查词结果区同一个桥），不另加按钮。
> - **窄屏左右滑**：WebView 在 Flutter 手势竞技场里声明了水平拖（TODO-896，框选要用），外层手势检测器拿不到。改为页面里认（popup.js `__fushiArticleSwipeDir`：单指、700 ms 内、水平位移 ≥ 64 px 且 ≥ 竖直位移两倍、无选区、起点不在可横向滚动的元素里；沙箱 frame 里同判据经 `swipe` 消息上报），经 `onArticleSwipe` 回到阅读区。竖排时不翻条。沙箱 frame 上报的 `swipe` 不查用户激活（已定，2026-12-11 用户确认）：Chromium 不给成了滑动的触摸授予激活（Android 平板 Chromium 实测，查激活时沙箱里的左右滑全被丢掉），改为 400 ms 节流。Android 实测在浏览器 Chromium 页里跑真 popup.js（宿主文档与沙箱 frame 内左右滑各报 ±1，短滑不报），未在 App 内的 Android System WebView 上测。
> - **页内监听按需挂载**：整条阅读的 wheel / keydown / touch 监听只在 `__fushiSetArticle` 进入时挂、退出时摘（BUG-1078 约定；扩展 content script 共用同一份 popup.js）。
> - **词典组（D2）**：只收 MDX 词典；组按查词语言分，页脚「日语 · N 本 ▾」在已装可见词典的语言之间切换（含「全部」）。 **（2026-12-24 起换成分类条，见 §7.5）**
> - **审查修复（2026-12-14）**：
>   - 依赖反转：dict_browse 只认 `DictBrowseReaderHost` / `DictBrowseArticleSurface` 两个窄接口，`DictionaryPopupWebView` 由词典页（`home_dictionary_page.dart` 的 `_DictBrowseArticleSurface`）构造；`DictionaryArticlePresentation` / `DictionaryBrowseBridge` 挪进只依赖 foundation 的 `dict_browse/dict_browse_presentation.dart`。翻阅整簇不再进 import 大环；阅读区焦点归属随词典页（BUG-5695 登记），不另立焦点所有者。
>   - 状态只读一次：`DictBrowseController.refreshGroup` 带序号（只应用最后一次发起的），一次问齐全部可见词条词典的状态，词典组、可翻阅判定、查词结果里的翻阅桥都读这一份；读失败保留上一次的组与阅读位置，标 `groupFailed` 并给重试（不再当成「都不可翻阅」清空后退栈）。原生库缺导出照常抛错，不折成 `unsupported`。
>   - 整条阅读的锚点请求：父页面不再对不透明源的沙箱 frame `postMessage(..., '*')`，辅助脚本随 `articleReady` 交一个 `MessagePort`，锚点请求只经它投递。
>   - 宽 / 窄判据只在词典页最外层按页面实际宽度算一次，传给页头开关、搜索区「翻阅 ↗」、正文与返回键。
>   - 偏好 `dict_browse_open_mode` / `dict_browse_match_mode` 收发枚举（`DictionaryPageMode` / `HeadwordMatch`），存储值不变。

**第 5 批：书签 / 历史（D12 已定；需先拍板 D14）**
- schema v188 两张表（+ 可选列）、迁移测试、仓库层、侧栏「书签 / 历史」。
- 验收：Drift 迁移测试（v187 → v188，存量数据不变）；仓库单测；itest 加一段书签 → 重启 → 打开。

**第 6 批：全文检索（需先拍板 D10）**
- 方案 A 的后台扫描作业 + 「全文」分栏。验收：ctest 正确性 + 取消；大词典实测耗时记进 spec。

## 10. 风险

- **R1 移动端内存**：导入 / 补建时的排序峰值约 150 MB（大辞林），iOS jetsam 风险。第 1 批用内存上限测试钉住，超了改分段排序 + 归并。
- **R2 32 位 Android**：`blobs.bin` 已是窗口映射（BUG-4013），`headwords.index` 30 MB 级整份映射在 32 位进程上可能失败；读取要走同一套窗口映射或分块读（待确认）。
- **R3 资源内部键污染**：如大辞林里 81 万条 `MONOKAKIDO:80:*`，按硬约束不特例，会出现在 A–Z 分段和部分一致结果里。通用缓解只有用户侧手段（待决 D17）。
- **R4 占位壳记录**：同一键下的占位记录（如 `data-mk-search-query` 壳）渲染后无可见内容。已按 D18 处理：查词弹窗与整条阅读共用 BUG-6046（#5103）的判空规则收起；一个键下全部记录都为空时，阅读区显示一行「本条无可显示的内容」，上一条 / 下一条照常可用。
- **R5 WebKit 竖排滚动口径**：见 §6.3，必须 Mac 真机验证。
- **R6 键量级**：部分一致的线性扫描在低端机上可能到数百毫秒，第 3 批实测后决定是否加索引。
- **R7 fold 与查词口径不一致**：翻阅的「完全一致」按 fold 相等，会比查词的精确键匹配更宽（`ラーメン` 与 `らあめん` 视为完全一致）。在 UI 文案上把「完全一致」定义清楚，不改查词口径。
- **R8 HomeDictionaryPage 体量**：已 3,049 行，翻阅逻辑若漏进来会更难维护；§7.1 已规定边界，审查时盯住。

## 11. 待决项

| # | 事项 | 选项与利弊 | 建议 |
|---|---|---|---|
| D1 | 「惯用句 / 汉字 / 例句」分栏是否读私有分类索引 | 读：贴近物書堂体验，但只对 moopoint 一家转换版有效，违背「只按通用规范」，格式变了就坏，还要为一家资源长期维护；不读：只有「词条」「全文」两个分栏，所有 MDX 行为一致 | 不读；分栏只做「词条」「全文」 |
| D2 | 词典组是否做用户自定义分组 | 自定义（GoldenDict 式）灵活但要新实体 + UI + 同步；派生自查词语言的可见词典零新概念 | 先派生，有需求再加 |
| D3 | 付録显示名 | 用键名（如 `appendix-kigo-01`）零成本但不好读；解压正文取第一个标题好读但每组多一次解压、且标题结构因词典而异 | 先用键名，后续可加「取正文首个 `<h*>`/`<title>`」的通用规则 |
| D4 | 别名合并是否给开关 | 不给：界面简单；给：想看全部键（GoldenDict 行为）的用户可关 | 默认合并，设置里给开关 |
| D5 | 存量词典的「关于」 | 静默缺失 / 在「关于」位置提示重导 / 主动批量提示 | 在该位置提示，不主动弹 |
| D6 | 查词弹窗里的 `entry://` 也改用 href 解析 | 改：与翻阅同一解析器，修掉「链接文字 ≠ 目标键」时查错词；不改：查词行为零变化 | 改（同类问题一次修），但这是查词行为变化，需点头 |
| D7 | 是否做「清浊二级」五十音排序 | 做：顺序与纸质国语辞典一致；代价是前方一致不再是连续区间，要区间 + 过滤 | v1 不做 |
| D8 | Yomitan 词典是否也可翻阅 | 否：结构化内容的整条阅读体验与 MDX 不同 | 2026-12-24 用户定：不做，见第 3 批实施记录 |
| D9 | 英文代码名 | `dictBrowse`（与「浏览」模块靠前缀区分）/ 另选 `peruse` 等不撞词的词 | `dictBrowse` + naming.md 登记 |
| D10 | 全文检索方案 | A 扫描作业 / B 倒排索引 / C Xapian（§4.8） | 先 A |
| D11 | 瘦客户端 / 互联对端的翻阅 | 只本机 / 加对端路由让手机翻电脑上的词典 | 先只本机 |
| D12 | 每本词典「竖排」设置存哪 | `DictionaryMetadata` 新列（随 v188 一起，重导继承）/ 动态偏好键族（无 schema 变更，删词典残留） | 新列，与书签 / 历史同一次 schema 升级。**已定（2026-12-11 用户确认）：存偏好 `dict_browse_vertical_dictionaries`，不加数据库列**（见第 4 批实现偏差） |
| D13 | 「本词典还有」是否按读音扩充 | MDX 无通用读音字段；按键首个假名段截取属于排版约定（【】），不是规范 | 只按命中键前缀；读音扩充不做 |
| D14 | 书签 / 历史是否跨设备同步 | 同步：方便，但词典名跨设备未必对应；不同步：只进备份 | 进备份、不同步 |
| D15 | 宽屏是否记住上次模式 | 记住：回来即是上次模式；不记：恒从查词开始 | 记住（会话内即可，不落偏好）— 需确认 |
| D16 | 是否提供 `dictionary.browse.open` 这类 UI 控制操作及其风险档位 | 有：AI / CLI 可「在词典中打开某词条」；UI 控制操作的 OpSpec 先例还没有 | 第 2 批只做两个只读操作，打开操作待定 |
| D17 | 资源内部键（R3）是否提供用户侧「隐藏以某前缀开头的键」 | 通用、按词典配置；但多一项设置 | **已定（2026-12-10）**：做，按词典配置、默认空，原始键字节前缀、区分大小写；引擎 / 门面 / 偏好键在第 2 批，设置界面在第 4 批（见第 2 批实现偏差） |
| D18 | 是否隐藏渲染后无可见文本的记录（R4） | 隐藏：占位壳不再显示空白块；但改变「全部记录都展示」的惯例，判据要在 JS 渲染后做 | **已定：隐藏**（BUG-6046 / #5103 判空规则，翻阅阅读区同一规则；全空时显示「本条无可显示的内容」） |
