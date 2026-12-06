## BUG-5748 · 边界规则不派生交给本仓库函数、在调用处同步执行的闭包
- **报告**：2026-12-02（架构重构 prefs-core 跟进 PR #4738 第三次复审：「闭包体不算」对同步回调不成立）
- **真实性**：✅ 真问题（守卫覆盖面缺口）。`fushi_boundary_failures_are_exceptions` 与它复用的
  `packages/fushi_lints/lib/src/rules/not_loaded_throws.dart` 派生，原先整体不进闭包体
  （`_ResolvedSites.visitFunctionExpression` / `_ParsedSites.visitFunctionExpression` 为空），理由是「闭包不在调用处
  执行」。这对同步回调不成立：`(j['items'] as List).map((e) => Foo.fromJson(e as Map<String, dynamic>)).toList()`
  这种最常见的解码写法里，强转在边界的 `try` 里同步失败、以 `TypeError` 穿过 `on Exception`。
  本 PR 已把**交给 SDK 同步回调成员**（`dart:core` / `dart:collection` 的 `map` / `where` / `forEach` / `fold` /
  `sort` / `List.generate` / `Map.update` 等，`syncCallbackMembers`）的闭包与 tear-off 并入调用点所在的体。
  剩下的一半：交给**本仓库**函数、由被调方在体内同步调用的闭包（如 `_withLock(() => …)`、`guard(() => …)`）
  仍不派生——要按被调方体内是否同步调用该形参（不在嵌套闭包里、不是 async 体里 await 之后）派生，跨库时要在解析树
  世界里按形参认调用；`parseUntrusted` / `parseRemoteJson` 的解码回调按声明库 + 名字豁免（与 `isRuntimeError`
  的白名单一样按类型认）。
- **[x] ① 已修复（PR #4738 第四次返工，2026-12-02）** — `not_loaded_throws.dart` 的 `syncCallbackArgument` 由
  「SDK 同步回调成员」扩成两种认法，`_ResolvedSites` / `_ParsedSites` 的闭包并入与 tear-off 访问都经它：
  - **按体派生**（`_invokesParameterSync`）：实参按位置 / 名字落到被调方的形参，被调方的声明从它所在库的解析树
    取（`getParsedLibraryByElement` + `getFragmentDeclaration`，每个库只解析一次、结果按元素缓存）。体是同步的、
    体里直接调用这个形参（`f(x)` / `f.call(x)`）、调用点不在嵌套闭包 / 局部函数里、形参没被同名局部遮蔽，才算在调用处
    同步执行。不限本仓库：任何取得到源码的库都按体认；`dart:*` 只认登记表。
    调用点在被调方的 `try` 里时按 catch 子句判**接住了哪些失败类型**（`_caughtByTry`，第五次复审收紧；被调方只有解析
    树，catch 类型按写出的名字判，`on ArgumentError` 认作接得住 `RangeError`）：按源码顺序，第一个覆盖某类失败的子句
    不 `rethrow`、不 `throw e`、不 `Error.throwWithStackTrace(e, …)` 才算接住它。
    - 接得住一切 Error（裸 `catch` / `on Object` / `on dynamic` / `on Error`，且它前面可能接住某种 Error 的子句也不原样
      带出去）：不算同步回调；
    - 只接住一部分（`parseUntrusted` / `parseContract` 接 `TypeError` / `NoSuchMethodError` / `RangeError` 再翻成
      `FormatException` / `InvariantError`）：闭包照样并入调用处，记下接住的类型；形状来源按它会抛的类型判
      （`as` / `!` → `TypeError`，`.first` / `.last` / `.single` → `StateError` / `NoSuchMethodError`，定位访问 →
      `RangeError` / `TypeError` / `NoSuchMethodError`），全被接住的不计（`coveredByCallee`），别的（显式抛的 Error、
      `.first` 的 `StateError`、派生出的失败、没装载就抛）照计；
    - 只接 `Exception` 族（`on FormatException`）、接住后原样带出去的：一个都没接住，闭包全部并入调用处。
    同一形参有几处调用点时取各处接住类型的交集。
  - **登记表**：SDK 的 `syncCallbackMembers` 补上 `fromIterable`（`Map` / `LinkedHashMap.fromIterable`）；新增
    `thirdPartySyncCallbackMembers`，按声明库前缀 + 名字登记核实过的第三方成员（`package:collection` 1.19.1 的
    `firstWhereOrNull` / `groupBy` / `sortedBy` / `mapIndexed` 等 50 个），补上「把回调转交给别的成员」、按体认不
    出来的写法（`sortedBy` 转给 `sortBy`）。
  - 管不到的：没登记的被调方把形参再转交出去（体里写 `items.forEach(f)`、`other(f)`）不按体认出（按体只认直接
    调用）；虚分派按静态目标派生。
- **[x] ② 已加自动化测试** — `packages/fushi_lints/test/boundary_failures_are_exceptions_test.dart`：
  `syncCallbacks_thirdPartyRegistryAndHigherOrderBodies`（package:collection 替身的 `firstWhereOrNull` / `sortedBy`、
  `LinkedHashMap.fromIterable`、本文件 / 别的包的同步高阶函数 `f()` / `f.call()` 报；被调方只接 `FormatException`
  的（`narrowCatch`）、接住后 `rethrow` 的（`rethrowCatch`）、`throw e` 抛回的、前面的
  `on TypeError` 子句 rethrow 的也报；被调方只接 `TypeError` 的（`shapeGuard`）：闭包里 `dyn as int` 不报、下标与
  显式 `throw ShapeError()` 照报；被调方裸 `catch` / `on Error` 后翻译掉的、存起来以后调的、async 体里调的不报）与 `syncCallbackRegistry_keyedByDeclaringLibrary`（别的包里同名 `sortedBy` 不算）。
- **备注**：BUG-5657 的隐式来源一半在这条修完之前不算完整覆盖；见 BUG-5657「管不到的」。
