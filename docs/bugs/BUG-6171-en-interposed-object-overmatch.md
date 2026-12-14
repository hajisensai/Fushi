## BUG-6171 · 英语短语动词「宾语插入」不设边界，大量误配（was hauled up → be up）
- **报告**：2026-12-15（评估「分开写的短语动词」时发现。原需求以为 `turn the lights off` / `give my keys back` 查不到短语词头；
  实测 develop 早已能查到——`interposed object` 规则对宾语不限词数，问题反过来是误配太多）
- **真实性**：✅ 真 bug。`native/fushidicts/fushidicts_src/deinflector.cpp` `Deinflector::deinflect_phrasal` 2)（修前 604–630 行）照搬
  Yomitan `phrasalVerbInterposedObject` 的正则：动词头之后到第一个小品词之间夹什么都算宾语，不看词数、不看标点、不看动词头是不是动词。
  整套英语配置（wty×2 + LDOCE5++ + OALD10 + Collins + ECDICT + MW + 两本词频）随机点击 23998 次，首条结果走这条规则的 538 次（2.2%），
  抽查大半是错的：`was hauled up` → be up、`have made up` → have up、`is the hired gun in` → be in、`The Caribou took off` → the off、
  `was cold, in` → be in、`Don't worry – she'll come round` → round。
- **[x] ① 已修复** — en.json `phrasalVerbs` 加三项约束，引擎读它们（缺字段时退回 Yomitan 原样，不设限）：
  - `interposedMaxWords: 4`：宾语最多 4 个词。
  - `interposedHeadExclude`：助动词 / 系动词 / 情态词 / 限定词 / 代词 / 连词不当动词头（按 ASCII 小写比，句首大写同样认）。
  - `interposedObjectExclude`：宾语里出现助动词、连词、关系词、主格代词就说明跨进了另一个分句。
  - 引擎另判：宾语 token 带句读标点（, ; : ! ? 引号 括号 – — …，或以 . 结尾）或没有字母数字时不算宾语。
  - 数据（同一配置、同一批 23998 次点击）：首条走宾语插入 538 → 226 次；去掉的抽查约九成五是误配，丢掉的真配主要是
    `had her best shoes on`（have 当动词头被挡；放开 have 会多 44 次首条，几乎全是 had been / have made 这类误配）。
    宾语上限 3 与 4 的对比：226 vs 220 次，4 能留住 `gave all my old clothes away`，取 4。
    41 句分开写的短语动词（turn the lights off、gave all my old clothes away、took his coat off …）：前三命中 40 → 39（丢 had her best shoes on），首条 34 → 33。
    LDOCE5++ 短语回测（scan 32，27573 条）：漏查 0.84% → 0.84%，首条 97.26% → 97.68%（+116，原来被宾语插入的误配抢走首条）。
- **[x] ② 已加自动化测试** —
  - `native/fushidicts/tests/en_interposed_object_lookup_test.cpp`（ctest，真 importer + 真 en.json / en_irregular.json）：P1–P4 真宾语插入
    （含首词变形、4 词宾语、撇号 / 连字符）照常还原；N1–N5（超 4 词、助动词头、句首 The、宾语跨分句、宾语带逗号 / 破折号、单独标点）不再还原。
    修前代码 + 修前 en.json：N 组 8 处 FAIL、P 组全绿。
  - `fushi/test/dictionary/en_phrasal_verbs_guard_test.dart`：三项约束的形状（上限范围、小写 ASCII、不重复、不与小品词重名、关键词在表）。
- **备注**：名词 / 形容词当动词头（`birds that feed off` → bird off、`grade school up` → grade up）没有词性信息挡不住，仍会误配。
