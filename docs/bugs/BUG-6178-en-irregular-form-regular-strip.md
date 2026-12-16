## BUG-6178 · 已登记为不规则形的词又被同类规则后缀剥一遍（hasn't → ha、best → b）
- **报告**：2026-12-15（用户：BUG-6173 / 6175 的遗留项，hasn't → `ha [negative contraction, 3rd pers. sing. pres]`）
- **真实性**：✅ 真 bug。`en_irregular.json` 的 irregular present 已有整词规则 `has → have`，可 has 恰好以 -s 结尾，
  en.json 3sg 的后缀规则 `s → ""` 照样把它剥成 ha；负缩约 `n't → ""` 输出 v（含 v_infl），于是 hasn't → has →(3sg) ha。
  同一机制：was → wa（3sg）、is → i（3sg）、best → b / be、better → bet（比较级）、fed / led / bled / sped → f / l / bl / sp（-ed）、
  can't / won't / shan't / ain't → ca / wo / sha / ai（`n't`）。根因：`native/fushidicts/fushidicts_src/deinflector.cpp`
  Deinflector::deinflect 的后缀规则循环（修前 489 行 `if (!admits(conditions, rule.conditions_in)) continue;` 之后）只核对条件，
  不知道这个词形已被登记为别的原形的不规则屈折；deinflect_phrasal 首词变形（修前 596 行）同理。
  does → doe、goes → goe 核查：does 是 doe（雌鹿）的名词复数，属另一类、合法，不动；goes 本就不产生 goe（`es` 规则对 goe 无词条）。
- **[x] ① 已修复** — 形态学的 blocking：transforms 组新增 `blocksRegular` 标记，打了标记的组里整词规则的 `from` 不再让
  **同语言、输入条件相交**的后缀规则剥（`Deinflector::blocked_by_irregular`，deinflect 末词与 deinflect_phrasal 首词两处）。
  `en_irregular.json` 给一读的不规则组打标记：irregular past / past participle / past/participle / present、negative contraction、
  irregular comparative / superlative。真有两读的不打：irregular plural（axes 也是 axe 的复数）、en.json 的双写拼写例外
  （putting 也是 put 的 -ing，E29 钉着）。名词复数等条件不相交的规则不受影响（does 仍是 doe 的复数）。
- **[x] ② 已加自动化测试** — `native/fushidicts/tests/en_inflection_lookup_test.cpp` J 组（J1–J14）：has / hasn't / was / best /
  can't / fed 不再剥出 ha / wa / b / ca / f，has → have、fed → feed、axes → axe / axis、does → doe / do 保留。修前 transforms
  （无标记）跑 J 组 6 处 FAIL，修后 PASS。`fushi/test/dictionary/en_irregular_transforms_guard_test.dart` 钉住打标记的组集合、
  en.json 不打。
- **备注**：回测（基线 = 上一提交 aee0d0bcced）：LDOCE5++ 短语 27573 条漏查 0.84% / 首条 97.32% 不变（得失 0/0）；tp.tsv 35/40 不变；
  英语随机点击种子 7 / 11 首条变 1 / 0 次（"is expected" 原首条是 is →(3sg) i 叠出的 expect，现为 is），去掉结果 42 / 74 条，
  全是上述错误剥法及其接上的重定向（has → a、can't → ca.、better → beat 等）；日语 1143 次查询 dump 与上一提交逐字节相同。
