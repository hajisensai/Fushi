## BUG-6199 · 跟随词典重定向时无视去变形规则与词条 rules（wty 英语查词噪声）
- **报告**：2026-12-08（用户整理英文词典时实测：导入 wty-en-en / wty-en-zh 原版后 lying → light year、running → rin、better → we'll / bettor；把重定向行的 rules 置空也挡不住，只能删行）
- **真实性**：✅ 真 bug。clang 编的 `fushidicts_ffi.dll` + 原版 wty-en-en（kaikki 2026.10.22）/ wty-en-zh 复现：
  `lying → ly[ing] | light year[ing,abbreviation]`、`running → rin[ing,past participle]`、
  `houses → housekey / housefire / houss[3rd pers. sing. pres,alternative]`、`taken → tak / tyek`、`men → maund / Man`。两处根因：
  1. **`native/fushidicts/fushidicts_src/lookup.cpp` `Lookup::filter_by_pos`（修前 691–698 行）按 `TermResult::rules` 判词性**，
     而这串 rules 是 `query.cpp` `append_term_records`（修前 792–797 行）把同 (表记, 读音) 的**所有行、所有词典**拼起来的并集。
     wty 的 `ly` 有一行 `n`（→ light year）和一行 `v`（→ lie），lying 经 -ing（要求 v）还原到 ly 时，`v` 行替 `n` 行放行，
     `n` 行的重定向随即被跟随；同理 `ly` 的名词原形行也被放行，ly 本身出现在结果里。另一本词典的同键行、无词性词典的
     通配 `*` 也会这样替别的行放行（日语里 つかぬ → 漬かる〔v1 规则配 v5r 动词〕、であった → や 等就是 `*` 放行的）。
     Yomitan 的 `_addEntriesToDeinflections` 是逐行判的。
  2. **`lookup.cpp` `merge_terms`（修前 304–324 行）无条件跟随经变形还原查到的键上的重定向**：running →(ing) run 后，
     又跟随「run 是 rin 的过去分词」，成了两层变形。
- **[x] ① 已修复** —
  - `GlossaryEntry` 新增 `rules`（该行自己的 rules，整本无词性的词典仍是 `*`）；`filter_by_pos` 改为逐条 glossary 判词性，
    词条的 `rules` 只并留下的行。
  - `merge_terms`：经变形还原（trace 非空）查到的键，**同一本词典对它另有正式释义**时不再跟随它的重定向（那时它就是原形，
    重定向说的是「它本身又是别的词的变形 / 异体」）；这本词典里这个键只剩重定向（LDOCE 的 `brush off → brush somebody/something off`、
    Jitendex 异体词条）照旧跟随。原样命中（含大小写等预处理）照旧全跟随（better 就是 good 的比较级）。
  - 排序：不带 rule 文本的重定向（`[formOf, []]`）不往 trace 里加东西，曾与原样命中打平再按词频把单词压到短语前
    （go back to the drawing board → drawing、me → I）；比较器把这一跳算一步（`LookupResult::unlabeled_redirect`）。
    带 rule 的重定向本来就多一步，原样命中恒在重定向结果之前。
  - 数据（`D:/hibiki-tmp/enr/`，原版 wty-en-en + wty-en-zh，仅 en / en_irregular 变形表）：
    lying `lying | ly | lie | lye | light year` → `lying | lie | lye`；running `running | run | rin` → `running | run`；
    houses 去掉 housekey / housefire / houss；taken 去掉 tak / tyek；men 去掉 maund / Man；went 去掉 go jump in the lake。
    整套英语配置（wty×2 + LDOCE5++ + OALD10 + Collins + ECDICT + MW + wordfreq / SUBTLEXus 词频）随机点击 11999 次：
    高亮长度变化 0；首条变化 684 次，抽查均为把短语 / 原词本身排回首位或去掉错误还原（came true → come true、
    made no bones about → make no bones about、The Caribou took off → 不再出 `the off`）。
    LDOCE5++ 短语回测（scan 32，27573 条）漏查 0.84% → 0.84%，首条 97.26% → 97.26%，得失 0 / 0。
    日语 64 本词典语料（`lookup_bench --dump`，1143 次查询）：结果数不变，删去的 108 条均为错误还原（であった → や、ていた → つ 等），
    1802 条结果少了无词性 / 词性不符行的释义。
- **[x] ② 已加自动化测试** — `native/fushidicts/tests/redirect_row_rules_lookup_test.cpp`（ctest 注册，真 importer + 真 en.json）：
  W1–W3 lying / running / houses 不再跟到 light year / rin / housekey，W4 原样命中照旧跟随，W5 只剩重定向的短语键变形后照样跟随，
  W6 不带 rule 的重定向排在原样命中后，W7 词条 rules 只并留下的行，W8 跨词典同键行不替别的词典放行。
  修前代码上跑：7 处 FAIL（W1×2、W2、W3、W6、W8×2）；修后 ctest 64/64 绿。
- **备注**：
  - 原样命中的重定向照旧跟随，所以 wty 的数据错误（better 行里的 `[["we'll", ["comparative"]]]`、ran → rin）仍会出现，
    只是排在原样命中与 good / well 之后（有词频词典时按词频）；要去掉得清理词典数据。
    （后续：better → we'll 已由 BUG-6172 处理——引用的 we'll 副词义项在 wty 里本身是重定向，悬空不跟。）
  - singing → `s[ing,ing]`、`se[ing,ing]` 这类 -ing 叠两次的还原是变形表本身的问题（en.json 的 ing 规则 v → v 可自我叠加），
    与重定向无关，本次未动。（后续：BUG-6173 已修。）
