## BUG-5773 · native_always 守卫规则 4 看不见经本仓库函数转一手罩住加载入口的兜底 catch
- **报告**：2026-12-02（PR #4738 第五次返工：`AppModel` 三条初始化入口并成唯一失败边界 `_runInitialisation` 后，
  `native_always_no_fallback_guard_test.dart` 的登记项 `catch 罩住 FushiDicts.loadPendingAsync` 对上 0 个处理块）
- **真实性**：✅ 真问题（守卫盲区，不是运行期 bug）。规则 4「兜底子句不得罩住加载入口」只看 `try` 体里**直接**引用的入口：
  入口闭包（`fushi/test/build/native_always_no_fallback_guard_test.dart` 里 `_Scan` 的「闭包，每个库各算一遍」循环，
  `if (!yields && !holders.contains(u.container)) continue;`）只在「声明类型提到句柄类型」与「句柄类成员」之间传播，
  普通调用方（如 `AppModel._initialiseOnce`）不进 reach。于是 `try { await _loadSteps(); } catch (_) { return null; }`
  这种把会触发加载的语句挪进本仓库 helper 的写法，兜底 catch 吞掉加载失败也不判红。
  当前代码没有借此吞加载失败的实例：`_runInitialisation`（`fushi/lib/src/models/app_model.dart`）是原先登记在案的初始化
  总出口，catch 体把失败交给 `_recordInitFailure` 停在「初始化失败」专屏，语义与登记理由一致。
- **[x] ① 已修复（PR #4738 第六次返工）** — `_Scan.of` 另算规则 4 专用的「同文件普通调用方」闭包 `triggerBy`
  （每个库、每个文件一张表：本文件里引用了该库入口的声明，及到不动点引用了它们的本文件声明），只用于判「兜底 `try`
  体会不会触发加载」，不进 `reach` / `acquire`，不影响规则 1 / 2 / 3；只沿本文件 / 本类可见的名字上溯（跨文件的公开
  调用方不在其列）。全仓重盘多出 13 处：
  - `AppModel._runInitialisation` 是终点（三条初始化入口的唯一失败边界，交给 `@failureOutlet` 落屏），按新身份
    `4|fushi/lib/src/models/app_model.dart|catch 罩住 AppModel._initialiseOnce` 重新登记，`_registeredCeiling` 4 → 5
    （恢复本 PR 删登记之前的额度）；
  - 其余 12 处都是真吞：兜底 catch 把原生库加载失败并进「这次用不了 → null / 空表 / 只记日志 / 下一轮再试」
    （语料库打开 / 查询 / 统计、弹幕 sidecar 解析——它的文档本来就写着加载失败「不吞成空表」、查词预热、词典格式升级、
    同步服务器启动、打码、AniDB 标题库缓存读取 / 下载、复习 profile 关联的两处收拾）。一律在兜底子句前点名
    `on NativeLibraryUnavailableError { rethrow; }`（同步服务器那处先收干净已绑的资源再转抛），与仓库里
    `manga_upscale_controller` / `interconnect_p2p` 的既有写法同形。
- **[x] ② 已加自动化测试** — `native_always_no_fallback_guard_test.dart`：合成源码自检「规则 4 沿本库的普通调用方
  上溯」（经本库私有 helper、part 文件、类内两层转手都红；rethrow 的不红；别的库同名私有函数不算；普通调用方不变成
  加载入口；跨库公开转手是待拍板的 skip 用例），
  真实源码变异 (o2)：在 `AppModel` 里另起一个只调 `_initialiseDictionaryPopupSteps` 的兜底 `try`，必须新增
  `4 catch 罩住 AppModel._initialiseDictionaryPopupSteps`。
- **[x] 闭包粒度改按库（PR #4738 第七次返工）** — 上面的「同文件」与 Dart 语义不符：私有名按库可见，`part` 文件与主文件
  同属一个库，part 文件里 `try { _steps(); } catch (_) {}` 罩住主文件私有 helper 原先不报。现在 `_Parsed.parts` 认
  `part '…';`，`_Scan.libraryOf` 把 part 文件映射到主文件，`_Entries` 的私有表按库键（`reach` / `acquire` 同样受益），
  `triggerBy` 按库求不动点（私有名、公开名、类内成员都在本库里传播）。全仓重盘零新增。自检加「part 文件罩住主文件私有
  helper → 报」「别的库同名私有函数 → 不报」。
  跨库的公开转手（别的库里罩住公开 helper）试过全仓求公开名不动点，多出 308 处高层兜底（含按名字撞车的噪声），是取舍
  不是盲修，挂拍板台 `design-native-always-rule4-cross-library`（建议以后）；自检里那一例写成「应当报」的 skip 用例，
  没有用「不报」断言把盲区固化。
- **备注**：PR #4738 先删了失效的登记并把上限 5 → 4（守卫看不见这条终点），本轮修掉盲区后按身份重新登记、上限回到 5。
