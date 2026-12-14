## BUG-6173 · 英语屈折规则能对同一个词叠用（singing → s[ing,ing]）
- **报告**：2026-12-15（用户：英语查词 singing 被还原成 `s[ing,ing]`）
- **真实性**：✅ 真 bug。`fushi/assets/transforms/en.json` 照抄 Yomitan english-transforms.js，past / ing / 3sg 都是 `conditionsIn ["v"] → conditionsOut ["v"]`、
  比较级 / 最高级都是 `adj → adj`：输出条件又满足自己（及同类屈折组）的输入条件，`Deinflector::deinflect_recursive`
  （`native/fushidicts/fushidicts_src/deinflector.cpp` 修前 489 行 `admits(conditions, rule.conditions_in)`）于是允许同一个词被剥两次。
  整套英语配置实测：singing → `s / se [ing,ing]`、ringing → `r / re`、bringing → `br`、seeded → `see / se [past,past]`、
  ceilings → `ceil [3sg, ing]`、process → `proc [3sg,3sg]`、bitterer → `bit [comparative,comparative]`、
  短语首词也一样（singing it up → `s up`）。Yomitan 上游同样写法、同样会叠（只是靠词典词性兜底）；名词复数早就是 np → ns，不会叠。
  - 顺带发现：`-able` 组条件方向写反（`conditionsIn ["v"] → conditionsOut ["adj"]`，Yomitan 是 `adj → v`）：带词性的词典上 kickable 落不到动词 kick，
    反而把 unreadable 落到形容词 unread。
- **[x] ① 已修复** — 照 np → ns 的写法给屈折链分条件（en.json 与 en_irregular.json 的条件块同一份）：
  - 新条件 `v_infl`（带屈折的动词）/ `v_base`（剥完屈折的动词原形）/ `v_phr_infl`（首词带屈折的短语动词，宾语插入的输出）/ `v_phr_base`（首词已还原的短语动词，phrasalVerbs.condition），
    `adj_infl` / `adj_base`；`v` 的子条件含 v_phr / v_infl / v_base，`v_phr` 的子条件含 v_phr_infl / v_phr_base / v_base，`adj` 含 adj_infl / adj_base，
    所以 rules 为 v / v_phr / adj 的词条收下的范围与修前相同。
  - past / ing / 3sg / 不规则动词组：`[v_infl, v_phr_infl] → [v_base]`；比较级 / 最高级（含不规则形容词）：`[adj_infl] → [adj_base]`；adverb 输出 `adj_base`（properly 不再接比较级剥成 prop）；
    `-able` 改为 `[adj] → [v_base]`；宾语插入输出 `v_phr_infl`。un- / dropped g / archaic / 否定缩约 / -y 等合法前置步骤仍输出可再屈折的 v / adj。
  - 引擎 `Deinflector::deinflect_phrasal` 首词变形：链上条件说的是上一步改过的词，主循环剥的是末词、这里改首词。首词还没还原过（不带 v_phr_base）且上一步把末词剥成了本规则输出的那类原形时照样放行，
    与修前 v → v 的放行范围相同（made the front pages → make the front page），只少了首词剥两次。
  - 数据（`D:/hibiki-tmp/enr/`，整套英语配置 wty×2 + LDOCE5++ + OALD10 + Collins + ECDICT + MW + 词频；基线 = PR #5246 头 2417ef0dd76）：
    singing `singing | sing | singe | s | se | -'s` → `singing | sing | singe`；seeded 去掉 see / se 的 [past,past]；ceilings 去掉 ceil；bitterer 去掉 bit；
    kickable → kick[-able]（修前查不到）。LDOCE5++ 短语回测（27573 条）漏查 0.84% → 0.84%、首条 97.26% → 97.26%，得失 0 / 0；
    短语人工集 tp.tsv 41 条首条 35 → 35、前三 40 → 40。随机点击（与 BUG-6172 合测）种子 7 / 11 共 23999 次首条变 10，抽查无回退；
    两层以上全是算法变形的结果两种子共去掉 147 条（brings → br、kings → k、needed → ne、press → pre、process → proc …）。日语不读 en.json，结果不受影响（见 BUG-6172 的日语语料对比）。
- **[x] ② 已加自动化测试** — `native/fushidicts/tests/en_inflection_lookup_test.cpp` H 组（H1–H17，叠用被挡、合法链 un- + ing / dropped g + ing / 宾语插入 + past / un- + 比较级 / -ly + -y / 末词 -s + 首词不规则过去式照旧）与
  I 组（-able 落到带词性的动词、不落到形容词 / 名词）；用修前的 en.json 跑 10 处 FAIL，首词放行改回只看 admits → H17 红，修后 PASS、ctest 64/64 绿。
  `fushi/test/dictionary/en_phrasal_verbs_guard_test.dart` 钉住新条件形状，并新增「屈折组（动词 / 比较级 / 复数）的输出展开集与输入展开集不相交」的通用守卫。
- **备注**：seeded → `see [past, past participle]` 这类「算法剥一层 + 词典重定向再说它是另一个词的过去分词」仍会出现：键在发重定向的词典里只剩重定向，按 BUG-6166 的口径照旧跟随（LDOCE 短语重定向靠这条）。
