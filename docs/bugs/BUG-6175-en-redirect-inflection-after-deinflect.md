## BUG-6175 · 变形还原后又跟随带屈折标签的词典重定向，成了两层屈折（seeded → see）
- **报告**：2026-12-15（用户：BUG-6172 / 6173 的遗留项，seeded → `see [past, past participle]`）
- **真实性**：✅ 真 bug。seeded →(past) seed 后，wty-en-zh 里 seed 只有一行 `seed → see [past participle]`（方言过去分词），
  `native/fushidicts/fushidicts_src/lookup.cpp` merge_terms（修前 396 行）按 BUG-6199 的口径对「本词典只剩重定向的键」照旧跟随，
  于是把「过去分词」再接在 past 还原后面：seeded 被当成「see 的过去分词的过去式」。同类：walking → walke `[ing, present participle]`、
  walked → walke `[past, past participle]`、doesn't → doe `[negative contraction, third-person singular present]`、
  ceilings → ceil `[3sg, present gerund participle and]`、feelings → feel `[3sg, ing, redirect]`。
  BUG-6199 那条「只剩重定向就跟随」是为 LDOCE 的短语重定向（brush off → brush somebody/something off，标签 `redirect`）与异体词条留的，
  这些不改变形层数；带屈折语义的重定向接在算法还原后面才是两层。
- **[x] ① 已修复** — merge_terms 跟随重定向时，经变形还原（trace 非空）查到的键不再跟随标签是屈折形的重定向（`is_inflection_label`）。
  判据只认 kaikki 的标准屈折标签词（past / participle / plural / present / singular / gerund / indicative / subjunctive / preterite /
  comparative / superlative / 人称），wty 把几条标签拼成一串（`past past participle simple and`）也认；`alt-of` / `alternative` /
  `misspelling` / LDOCE `redirect` / Jitendex `alternative kanji` 不算，wty-zh 的 `redirected from X`（X 是页名）整条跳过。
  原样命中（trace 为空）照旧跟随全部重定向（made → mak / myek 的方言过去式不丢）。
  - 数据（`D:/hibiki-tmp/enr/`，基线 = PR #5246 头 2417ef0dd76 的引擎 + 原 en.json；与 BUG-6174 合测，单独效果另注）：
    seeded `seeded | seed | see | se` → `seeded | seed`；walking 去掉 walke；doesn't 去掉 doe；walked away 去掉 walke。
    LDOCE5++ 短语回测（27573 条，scan 32）单独开本规则：漏查 0.84% → 0.84%、首条 97.26% → 97.26%，得失 0 / 0、首条得失 0 / 0。
    英语随机点击（种子 7 / 11）比上一提交多去掉 15 / 12 条这类重定向结果。
    日语 51 本词典语料：Jitendex / wty-ja 的重定向标签是 alt-of / alternative kanji / redirected from，不含屈折标签词，本规则不去掉任何结果
    （结果总数 16033 不变；与 BUG-6174 合测时的差异全是同分结果的先后）。
- **[x] ② 已加自动化测试** — `native/fushidicts/tests/redirect_row_rules_lookup_test.cpp` W12–W14：seeded / ceilings 不再跟到 see / ceil（含拼接标签），
  coloured 照旧跟 alt-of 到 color，原样命中 wend 照旧跟到 go [past]。去掉 `is_inflection_label` 那一行 → W12 两处红；修后 ctest 64/64 绿。
- **备注**：屈折标签词表是 kaikki 标签体系（语言无关的英文标签）的子集，写在 lookup.cpp 一处；别的词典若用自造的屈折标签，不在表里的照旧跟随（与修前相同）。
