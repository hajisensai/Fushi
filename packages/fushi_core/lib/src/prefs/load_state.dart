/// 标记「应用 / 偏好装载状态」的来源字段与对外暴露它的成员。
///
/// 装载状态（应用初始化完没有、偏好装载了没有、库开着没有）每被读成一个值，就是一个
/// 「还没就绪时走另一条路」的分支点：拿它门控偏好读取、未就绪给默认值，就是在拿出厂值
/// 冒充用户设置（BUG-207 一类）。`fushi_lints` 的 `fushi_preferences_via_prefs_core`
/// 规则（ready-check）按这个标记认来源：对带标记成员的每次读取、以及由它经本文件局部
/// 数据流派生的值的每次读取都计一处，只有账本里写明生产理由的生命周期门有额度。
///
/// 只标三类：装载状态的**来源字段**；**原样对外暴露**它的成员（成员体里对来源的读取
/// 不计，计在使用方）；把已装载状态递给子树的 **`InheritedWidget` 宿主类**（如
/// `ShortcutBindingScope`）——按祖先探它在不在（`getInheritedWidgetOfExactType` /
/// `dependOnInheritedWidgetOfExactType` / `findAncestorWidgetOfExactType` 的结果被当值问，
/// 而不是 `?? (throw …)` / `!` 当必有）同样计一处。读来源却不带标记的成员，规则在成员体里计数。
final class LoadState {
  const LoadState();
}

/// 见 [LoadState]。
const LoadState loadState = LoadState();

/// 标记「没装载就抛 [PrefsNotLoadedError]」、而 `fushi_lints` 从调用图派生不出来的访问。
///
/// 去掉「装载了没有」的分支以后，同一个问法的另一种写法是靠异常问：在 `try` 里做一次没装载
/// 就抛的访问、`catch` 住再给默认值。`fushi_lints` 的 ready-check 按调用图跨库派生这类
/// 访问（体里有没被自己接住的 `throw PrefsNotLoadedError`，或访问了另一个这类成员——转发者、
/// 类型化 getter、懒初始化字段、构造初始化、`ref.watch` / `read` 读到的 provider 创建函数都
/// 由体派生），不要求标记。这个标记只是派生边界外的补充来源，不是必须的：返回 provider 的
/// 函数（`prefProvider(key)`，读它的地方经函数返回值才到 provider）、抽象接口成员（经接口
/// 的静态类型访问看不见别的库里的实现）。标在有体的成员 / 变量上是多余的，规则当一处
/// 不可记账的 ready-check 报出来（派生已经覆盖，留着只会让人以为必须手写）。
final class ThrowsUntilLoaded {
  const ThrowsUntilLoaded();
}

/// 见 [ThrowsUntilLoaded]。
const ThrowsUntilLoaded throwsUntilLoaded = ThrowsUntilLoaded();

/// 标记「失败出口」：把接住的任何失败（含 [PrefsNotLoadedError]）落成用户看得见的终态（初始化失败专屏
/// 这类），不给默认值、不带着「没装载」继续跑。
///
/// 进程最外层的出口（应用初始化总出口）必须接住一切失败——再抛只会落到没人接的 zone、停在启动画面——
/// 但接住「没装载」在句法上与「靠异常问、没装载走另一条路」同形。`fushi_lints` 的 ready-check 按这个
/// 标记加结构把两者分开：`catch` 子句体**只有一句**对带标记成员的调用、并且这个 `try` 是终态（返回
/// `void` / `Future<void>` 的具名函数体的最后一条语句，catch 之后直接落到函数结束、没有路能把默认值
/// 带出去）时，失败在出口终结，这个 `try` 按**调用方**算一处 ready-check（不按 try 体里的每次访问算），
/// 只有账本里写明那个终态的有额度；出口的声明本身不计。不是终态的照常按访问计。不用
/// `on PrefsNotLoadedError { rethrow; }` 绕开计数：重抛在最外层没有人接。
final class FailureOutlet {
  const FailureOutlet();
}

/// 见 [FailureOutlet]。
const FailureOutlet failureOutlet = FailureOutlet();

/// 偏好（或绑在偏好上的进程状态）还没装载就被读：读到的只会是出厂值，拿它冒充用户设置
/// 是 BUG-207 一类。专用类型让「接住没装载的失败」在静态上可认（见 [ThrowsUntilLoaded]）；
/// 它是 [StateError]，沿用「状态不对」这一族的既有处理。
final class PrefsNotLoadedError extends StateError {
  PrefsNotLoadedError(super.message);
}
