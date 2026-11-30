/// 标记「应用 / 偏好装载状态」的来源字段与对外暴露它的成员。
///
/// 装载状态（应用初始化完没有、偏好装载了没有、库开着没有）每被读成一个值，就是一个
/// 「还没就绪时走另一条路」的分支点：拿它门控偏好读取、未就绪给默认值，就是在拿出厂值
/// 冒充用户设置（BUG-207 一类）。`fushi_lints` 的 `fushi_preferences_via_prefs_core`
/// 规则（ready-check）按这个标记认来源：对带标记成员的每次读取、以及由它经本文件局部
/// 数据流派生的值的每次读取都计一处，只有账本里写明生产理由的生命周期门有额度。
///
/// 只标两类：装载状态的**来源字段**，和**原样对外暴露**它的成员（成员体里对来源的读取
/// 不计，计在使用方）。读来源却不带标记的成员，规则在成员体里计数。
final class LoadState {
  const LoadState();
}

/// 见 [LoadState]。
const LoadState loadState = LoadState();

/// 标记「没装载就抛 [PrefsNotLoadedError]」的访问器（getter / 方法 / 顶层变量）。
///
/// 去掉「装载了没有」的分支以后，同一个问法的另一种写法是靠异常问：在 `try` 里读一个
/// 没装载就抛的访问器、`catch` 住再给默认值。`fushi_lints` 的 ready-check 按这个标记认
/// 这类访问器：`try` 体里读到它（或经本文件局部数据流读到它的局部函数 / 私有成员），而
/// 某个 `catch` 子句接得住 [PrefsNotLoadedError]（无 `on`、`on Object` / `Error` /
/// `StateError` / `PrefsNotLoadedError`），就计一处。
///
/// 直接 `throw PrefsNotLoadedError(...)`（或经同一库里的私有成员抛）的公开成员必须带这个
/// 标记，规则的 `unmarked-thrower` 一类按抛出表达式的静态类型认、没带就红：标记集合由
/// 抛出类型闭合，不靠手写名单。
final class ThrowsUntilLoaded {
  const ThrowsUntilLoaded();
}

/// 见 [ThrowsUntilLoaded]。
const ThrowsUntilLoaded throwsUntilLoaded = ThrowsUntilLoaded();

/// 偏好（或绑在偏好上的进程状态）还没装载就被读：读到的只会是出厂值，拿它冒充用户设置
/// 是 BUG-207 一类。专用类型让「接住没装载的失败」在静态上可认（见 [ThrowsUntilLoaded]）；
/// 它是 [StateError]，沿用「状态不对」这一族的既有处理。
final class PrefsNotLoadedError extends StateError {
  PrefsNotLoadedError(super.message);
}
