## BUG-6172 · 跟随词典重定向时不核对目标在本词典里能否落地（better → we'll）
- **报告**：2026-12-15（用户：原版 wty-en-en 查 better，结果里有 `we'll [comparative]`；BUG-6199 当时判「wty 数据错误、只能清词典」，要求核实）
- **真实性**：✅ 真 bug（数据与引擎各占一半）。
  - **原始行确实指向 we'll，不是撇号折叠造出来的**：wty-en-en（revision 2026.12.13）`term_bank_37.json` 原文
    `["better","","non-lemma","adv",0,[["we'll",["comparative"]]],0,""]`、`["best","","non-lemma","adv",0,[["we'll",["superlative"]]],0,""]`；
    同一本词典里正确的 `["better","","non-lemma","adv",0,[["well",["comparative"]]],0,""]` 另有一行（term_bank_36）。
    来源是 Wiktionary 的 we'll 页把「well 的误拼 / 异体」副词义项也挂了 comparative better / superlative best，kaikki 据此生成 form-of 行。
    导入 / 撇号归一（BUG-2056）都没有碰这个串：引擎拿到的就是字面 `we'll`。
  - **但引擎把它跟到了一个同形异义词上**：wty 的 we'll 只有两行——`["we'll","","non-lemma","adv",0,[["well",["alt-of"]],["well",["misspelling"]]]]`
    （副词义项本身又是重定向）和一条**无词性**的缩约 `["we'll","","contr","",…]`（we will）。
    `native/fushidicts/fushidicts_src/lookup.cpp` 跟随重定向处（修前 483–487 行）按目标串整键 `query_raw` 后无条件并入，
    副词重定向行被 merge_terms 摘掉，剩下的缩约释义（以及 LDOCE / Collins / ECDICT 的 we'll）就以「better 的比较级原形」出现在结果里。
    「better 是 we'll（副词）的比较级」这条引用在 wty 自己那里落不了地：它引用的 (we'll, 副词) 义项不是原形。
    同类：wty-en-zh 的 `["better","","non-lemma","adj",0,[["best",["comparative"]]]]`（best 在该词典只剩 adj 重定向）、
    `our → are〔alt-of〕`（are 只是 be 的变形）、`is → i's`、`a → thye`、Jitendex/wty-ja 的 `国境 → 国界`、`スマートフォン → スマートホン`（互指）。
- **[x] ① 已修复** — `lookup.cpp` 跟随重定向前先 `redirect_lands`：重定向行记下所在词典与该行词性（`RedirectTarget::source_dict / source_rules`），
  在**发出它的那本词典**里核对目标——有与该行词性相容的行（`rows_share_pos`：变形条件有交集，或词性标记相同，pron / prep 等也认）时其中须有正式释义；
  没有相容行（LDOCE 短语目标行不写词性）时有任何正式释义即可；本词典收了目标却全是重定向则不跟；本词典根本没收目标时无从核对，照旧跟随（Yomitan 行为）。
  落了地仍整键并入所有词典的同键词条，与修前相同。
  - 数据（`D:/hibiki-tmp/enr/`，基线 = PR #5246 头 2417ef0dd76 的引擎 + 原 en.json）：
    better `better | good | well | best | we'll | bettor | had better | beat` → `better | good | well | bettor | had better | beat`；best 去掉 we'll。
    LDOCE5++ 短语回测（27573 条，scan 32）漏查 0.84% → 0.84%，首条 97.26% → 97.26%，得失 0 / 0、首条得失 0 / 0。
    整套英语配置随机点击（与 BUG-6173 合测）：种子 7 共 11999 次首条变 6、种子 11 共 12000 次首条变 4，抽查均为同分 LDOCE 重定向目标的先后互换或去掉错误还原；
    两种子共去掉 1753 条悬空重定向结果（our → are、a → thye、is → i's、them → him/her、did → de …）。
    日语 51 本词典语料（`lookup_bench --dump`，1143 次查询，scan 16 / max 16）：首条变化 0；结果 16035 → 16033，
    去掉的 31 条为 alt-of 链（国境 → 国界、終わって → 終る、スマートフォン → スマートホン）、`此の → 此`（wty-ja-zh 的此只剩重定向）与 max 16 截断挤出的末位，补进 29 条为截断空出的位置。
- **[x] ② 已加自动化测试** — `native/fushidicts/tests/redirect_row_rules_lookup_test.cpp` W9–W11（真 importer + 真 en.json）：
  W9 better 的 adv 行指向 we'll（本词典只有无词性缩约 + adv 重定向）不跟、另一本无词性词典的 we'll 也不被拉进来，better → good / well 照旧跟随且并入别的词典；
  W10 不写词性的重定向行只要目标有正式释义就跟；W11 pron 这类变形表外的词性按标记比对。去掉 `redirect_lands` 判断 → W9 红；修后 ctest 64/64 绿。
- **备注**：wty 原始数据本身确有这条错误行（Wiktionary we'll 页的 head 模板），能从 Wiktionary 改掉最好；引擎这边按「引用须在本词典落地」处理后，不必再清词典。
