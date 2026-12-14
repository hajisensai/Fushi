## BUG-6174 · 比较器打平的结果先后不确定，随别的结果增减而互换
- **报告**：2026-12-15（用户：BUG-6172 / 6173 回测里同分的 LDOCE 重定向目标互换首条）
- **真实性**：✅ 真 bug。`native/fushidicts/fushidicts_src/lookup.cpp` 末尾的 `std::ranges::partial_sort` 比较器最后一档是
  「表记 == 读音」（修前 780 行），各档全打平时返回 false；partial_sort 不稳定，打平结果的先后取决于输入排列（result_map 的键序 +
  堆操作），于是别处增减一条无关结果，`is meant to be` 的首条就在 be meant to be something 与 be meant to be good/excellent/bad etc
  之间来回换（BUG-6172 回测里 6 次首条变化有 4 次是这种），`a soft option` / `is the envy of` / `brings them about` 同理；
  max_results 截断时哪条被截掉也随之变化（日语语料每次都有几百条同分结果在第 16 名附近进出）。
- **[x] ① 已修复** — 比较器各档全平时补全序次级键：
  1) 词头词数与点中原文词数之差小的先：going to press → go to press 先于把 going to 当将来时剥掉的 press，bear it in mind → bear something in mind
     先于丢了宾语的 bear in mind，falling to pieces → fall to pieces 先于多出 be 的 be falling to pieces/bits；
  2) 词典注册顺序（`LookupResult::dictionary_rank`，结果里最靠前的词典的下标；用户排前的词典优先，同 Yomitan 词典序）；
  3) (表记, 读音) 字典序（result_map 的键，结果间唯一）。
  选型数据（LDOCE5++ 短语回测 27573 条，同一引擎只换次级键）：只按词典序 + 字典序 首条 97.26% → 97.14%（得 14 失 47）；
  加「释义条数多的先 + 发现顺序」97.12%（得 2 失 42）；「词头长的先」97.26%（得 14 失 15）；「词头词与原文词吻合度」97.20%（得 14 失 30）；
  **词数差**（本方案）97.32%（得 16 失 0），采用。
  - 合测数据（与 BUG-6175 一起，基线 = PR #5246 头 2417ef0dd76）：LDOCE5++ 漏查 0.84% → 0.84%、首条 97.26% → 97.32%（得 16 失 0）；
    短语人工集 tp.tsv 41 条首条 35 → 35、前三 40 → 40；英语随机点击种子 7 / 11 首条变 45 / 31，
    全是原来打平的结果换成确定顺序（trade at something 先于 trade-at、off your feet 先于 knock/lift etc somebody off their feet、
    fall to pieces 先于 be falling to pieces/bits、hang around with somebody 先于 hang-around-with 等），抽查未见变差；
    日语 1143 次查询首条变 7（全是原本同分的候选之间换成按词典序 / 字典序：しちゃった → 師長 / 使丁、ろが → 露芽 / 露臥 等），
    结果总数 16033 不变，第 16 名附近进出的同分结果换成确定的那一批。
- **[x] ② 已加自动化测试** — `native/fushidicts/tests/redirect_row_rules_lookup_test.cpp` W15–W17：同一本词典里打平的两个目标与行序无关、按表记字典序；
  两本词典完全打平时注册在前的词典先；词数与原文相符的目标先。去掉次级键 → W16 / W17 红（W15 两种行序在修前恰好也排成字典序）；修后 ctest 64/64 绿。
