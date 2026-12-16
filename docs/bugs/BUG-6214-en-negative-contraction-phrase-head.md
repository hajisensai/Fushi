## BUG-6214 · 英语否定缩约当短语首词查不到短语词条（wasn't around ↛ be around）
- **报告**：2026-12-15（用户：视频字幕「...I wasn't around for that part.」点 wasn't 只出 wasn't / be，查词页手搜 be around 却有词条）
- **真实性**：✅ 真 bug。`fushi/assets/transforms/en_irregular.json` 的 `negative contraction` 组没打 `phrasalVerb`，
  `Deinflector::deinflect_phrasal` 1)（`native/fushidicts/fushidicts_src/deinflector.cpp`）只让打了标记的组参与首词变形，
  所以 "wasn't around" 的首词 wasn't 还原不到 was → be；单词 wasn't → be 照常（整串后缀扫描）。同类：isn't / weren't around、
  hasn't / haven't got、won't be around。
- **[x] ① 已修复** —
  - `negative contraction` 组加 `phrasalVerb: true`：wasn't around → was around → be around（链 negative contraction / irregular past）。
  - 只打标记带出三类噪声，一并按根因挡住：
    - 否定缩约当「宾语插入」的动词头：didn't turn up → didn't up → do up。否定缩约后面只跟动词短语、不跟宾语，
      全部 22 个进 `phrasalVerbs.interposedHeadExclude` / `interposedObjectExclude`。
    - 否定 do 助动词当首词：didn't want → do want（撞强调 do 的词条、意思还反了）。新增 `phrasalVerbs.phraseHeadExclude`
      （don't / doesn't / didn't），首词变形跳过它们；肯定 did / does 不进（did up her coat → do up）。
    - 短语还原后又被整串前缀剥成单词：won't I? → will I → I、won't even → even。`deinflect_recursive` 加 `phrase_only`：
      链上走过短语还原（首词变形 / 宾语插入 / 代词占位）后候选串必须仍是多词。这也去掉了肯定形的同类旧噪声
      （would discuss → will discuss → discuss 顶到首条，点 would 首条回到 would）。
  - 同类旧噪声一并修：Yomitan 的助动词整串前缀（`will ` / `don't ` / `do not ` / `going to `）剥完以代词 / 副词起头
    （don't you guys → you、will I? → I、will just → just、don't even → even）。引擎让 prefix 规则也读 `stemExclude`
    （与 suffix 规则同语义：剥完的整串匹配即不成立），en.json 四条前缀规则挂同一个模式：剩余串首词是人称代词或
    not / never / ever / even / just / also / always / still / really / only / already。`there` 不进（Will there be → there be 是真词条）。
  - 数据（wty-en-en + LDOCE5++，与 BUG-6171 同一批语料，基线 = PR #5250）：
    - 全语料 2780 次「点否定缩约」首条变化 223 次，前几位：have got 17、don't worry 10、don't know 8、be to 6、have to 5、
      be able to 4、be there 4、be on 3、put it past 3、go bust / admit defeat / break the bank …；
      do want 48、单词 be 34、I / even / just 等「助动词后一个词」顶首条的全部消失。
    - 随机点击 23999 次首条变化 33 次，绝大多数是 would / did not / does not 起头点击首条回到助动词本身（上一条的旧噪声）。
      剩一条 lay my hands on 首条在 lay one's hands on / lay on 间互换：两者匹配长度、链长都相同，是打平项排序；
      PR #5246 的全序第一档「词头与原文词数差小的先」会把 lay one's hands on 排回首条，本 PR 不另修。
    - 加上前缀约束后：点否定缩约首条变化 280 次（多出的是 don't you / don't even 首条回到 don't，71 次）；随机点击首条变化 42 次，
      除上面那条打平外全是首条回到助动词本身或新命中短语（won't go bust → go bust、wouldn't bet on → bet on）。
    - LDOCE5++ 短语回测（scan 32，27573 条）：漏查 0.84% → 0.84%、首条 97.68% → 97.68%，无得失；单次查询 0.159 → 0.172 ms（两边并行跑，噪声量级）。
- **[x] ② 已加自动化测试** —
  - `native/fushidicts/tests/en_negative_contraction_phrase_lookup_test.cpp`（ctest，真 importer + 真 en.json / en_irregular.json）：
    H1–H4 否定缩约首词还原到 be around / have got；N1 didn't / doesn't want ↛ do want；N2 didn't turn up ↛ do up；
    N3 won't I? ↛ I、would even ↛ even；N4 don't you guys ↛ you、will I? ↛ I、will just ↛ just、going to even ↛ even；
    P1–P5 did up / will give up / would give up / 单词 wasn't / don't give up 照旧。
    修前 en.json / en_irregular.json：H 组 5 处 FAIL；只去掉前缀规则的 stemExclude：N4 组 4 处 FAIL。本地 clang 全量 ctest 65/65 绿。
  - `fushi/test/dictionary/en_phrasal_verbs_guard_test.dart`：negative contraction 进 phrasalVerb 组清单；排除表允许 `n't` 形；
    `phraseHeadExclude` 只含否定 do 助动词。
  - `fushi/test/dictionary/en_stem_exclude_guard_test.dart`：stemExclude 允许挂在 prefix 规则上（共 16 条、前缀 4 条），
    并钉住前缀模式挡 / 放的样例。
- **备注**：依赖 PR #5250（interposedHeadExclude 等字段由它引入），本分支叠在 `pr/en-phrase-gap` 上。
