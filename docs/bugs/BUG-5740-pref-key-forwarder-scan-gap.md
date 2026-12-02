## BUG-5740 · 偏好键守卫看不见带键形参的转发包装与 containsKey 的字面量键
- **报告**：2026-12-02（PR #4738 第二次复审 nit）
- **真实性**：✅ 真问题（守卫缺口，现存键都已登记）。偏好键守卫的扫描面按入口**方法名**的正则派生
  （`fushi/test/helpers/pref_entry_points.dart:13-35`：`getPref*` / `setPref*` / `prefOf` / `prefOrNull`）。带键形参的
  私有包装（`fushi/lib/src/models/preferences_repository.dart` `_goal('study_goal_daily_minutes', …)` 一带、
  `_galHookColor('gal_hook_text_color', …)`）与仓库层 `containsKey('popup_dictionary_columns')` 直接收字面量键，
  守卫看不到；新写一个 `_goal('new_key', 10)` 就能绕过登记。
- **[ ] ① 未修复** — 根本解是架构方案 F2：读写只收类型化的 `PrefKey`（`prefs.get(PrefKey)`），键从类型上就必须
  先登记，包装函数的形参也只能是 `PrefKey`，扫描面问题随之消失。
  试过的中间方案（PR #4738，没有采用）：在正则世界里派生「把 `String` 形参原样交给入口的函数」当转发入口。
  dist 实测两处都不成立：派生出的 `_readBool` / `read` / `remove` / `stored` 一类转发里，有的会先给形参加命名空间
  前缀（`reader_settings.dart` 的来源短键），派生出的名字又太泛，把 `reader_settings.dart` 的短键和
  `apple_music_catalog_client.dart` 的路径串都当成了未登记的偏好键（键登记 200+ 条、动态键族 70+ 条误报）；
  全仓不动点扫描还让 `magpie_per_game_upscaling_test` 超过 30 秒超时。按文本派生分不清「转发」和「加工后转发」，
  只有类型能分清。
- **[ ] ② 未加自动化测试** — F2 落地时守卫改成「读写入口的键参数类型是 `PrefKey`」（analyzer 规则），那时补测试。
- **进展（PR #4738 第 9 次复审 nit 后）**：偏好键守卫的默认值对账改成按键的**来源**判（`fushi/test/helpers/pref_key_source_scan.dart`
  `resolvePrefKeyArgument`：常量 / 常量别名 / 局部 `final` 转一手顺着初值解析，参数转发、实例成员、下标、`this.x`、对不到登记键族的
  动态键都算解析不出），解析不出又写了字面量默认值的调用点一律红；存量 32 处（带键形参的转发包装 + 经 `PositionPrefKeys` 对象 / getter
  拼的动态键）收进 `preference_keys_guard_test.dart` 的 `_kUnverifiableDefaultSites`，只减不增，F2 落地时清零。
- **进展（PR #4818 复审后）**：原名单按 `路径|键实参原文` 去重，同文件同名形参的新转发包装被旧条目盖住（实测绕过）。名单改成
  `路径|声明路径|键实参` → 处数（现 38 条、39 处；口径变了、存量没有增加：上一段的 32 是按 `路径|键实参` 去重后的条数，
  同文件同名形参的多个包装、同一声明里的多处调用都只算 1 条），守卫双向逐项比次数，新包装 / 同声明多一处 / 删一处不改名单都红；
  键实参的局部绑定改成按作用域由内向外找（闭包形参、for-in、模式变量、catch 遮蔽外层常量）。登记守卫（「偏好读写入口的键必须有
  登记」）原先用另一套只认限定名的解析器，`final k = 'new_pref'; setPref(k, …)` 能绕过；现两条守卫共用
  `resolvePrefKeyArgument`（经 `prefKeyCalls`），旧解析器删掉，默认值对账里解析成常量却没登记的键也红。收口时扫出两个一直没登记的
  存量键 `dict_style_rules`、`update_check_cache`（经不带 k 前缀的常量读写），按登记前的生效策略登记进 `app_pref_keys.dart`。
- **进展（PR #4818 第三次复审后）**：另一类缺口——**直接调用点**上解析不出键名的键，登记守卫一律放过（复审在 `lib/src/` 放探针实测：
  `var k = '…'; setPref(k, …)`、`setPref(b ? 'a' : 'b', …)`、`const ks = ['…']; setPref(ks[0], …)`、`var k = '…'; getPref(k)`
  四种写法全绿；默认值对账只卡写了字面量默认值的那部分）。现登记守卫与默认值对账同一口径：键实参来源是 opaque / parameter 的调用点
  按 `路径|声明路径|键实参` 计次，收进 `preference_keys_guard_test.dart` 的 `_kUnresolvedKeySites`（现 84 条、86 处：存储层实现、带键形参的
  转发包装、实例成员作键、批量写的 Map 字面量等），双向逐项比次数，上面四种写法都作为新增报红；dynamicKey 仍归动态键族守卫。
  名字登记表 `lib/src/models/preference_keys.dart` 改按完整相对路径跳过，同名后缀的新文件照扫。**F2 落地时这份名单与
  `_kUnverifiableDefaultSites` 一起清零。**
- **进展（PR #4818 第四次复审后）**：上一段的「dynamicKey 仍归动态键族守卫」是缺口：键族守卫只查拆得出写死前后缀的调用点，拆不出的
  不产出模式、不会报红，登记守卫却无条件放过它（复审在 `lib/src/` 放探针实测：`static final String _kX = '…'; setPref(_kX, …)`、
  不带 `this.` 的实例字段 `setPref(_field, …)`、体里没有字面量的键构造函数 `setPref(_keyOf(o), …)`、`getPref(_field)` 四种写法全绿）。
  现「这个调用点的键解出来没有」只判一次：`fushi/test/helpers/pref_key_source_scan.dart` 的 `prefKeyVerdict`，按
  `DynamicPrefKeyScanner.callPatterns`（按调用偏移的唯一模式索引，键族守卫的 `patterns()` 也由它汇总）判，dynamicKey 只有拆出至少一个
  模式才交给键族守卫，拆不出的与 opaque / parameter 一样计次；登记守卫与默认值对账都走它。存量这类调用点（经 `PositionPrefKeys` /
  `scope.key(…)` / 实例字段 / 前后缀全是变量的插值拼的键等）补进 `_kUnresolvedKeySites`（现 208 条、220 处，新增 124 条、134 处都是
  原本就漏过的存量，不是新代码），上面四种写法都作为名单新增报红。**这类缺口同样等 F2 落地时清零。**
- **备注**：在 F2 之前，新增带键形参的包装函数时，调用点改用 `prefOf` / `setPref*` 直接写键（或把包装的形参改成
  已登记的 `PrefKey` 常量），不要新增收裸字符串键的包装。
