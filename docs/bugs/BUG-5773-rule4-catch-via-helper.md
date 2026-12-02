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
- **[ ] ① 未修复** — 根本方案：入口闭包对「普通调用方」也传播，但只用于规则 4 的「这个 `try` 体会不会触发加载」判定
  （不让它们变成「拿句柄」的入口、不影响规则 1 / 2），全仓重盘后把命中的终点出口按身份重新登记。会改变守卫的判定范围、
  可能盘出一批新的终点出口要定性，留给守卫维护方单独做。
- **[ ] ② 未加自动化测试** — 随 ① 补变异实测：在真实源码里把加载语句挪进同文件私有 helper，外层兜底 catch 吞掉，必须判红。
- **备注**：PR #4738 删掉了失效的 `AppModel` 登记项并把 `_registeredCeiling` 5 → 4。
