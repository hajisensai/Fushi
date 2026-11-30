/// 偏好库的**原语读取面**标记（架构重构 C5 / `fushi_ops_gate_reads`）。
///
/// `preferences` 是一张 `(key, value)` 万能表：凡是让调用方**按自己给的键**（或整表 /
/// 整前缀）读到偏好值的成员，拿任何键都能读到任何状态——包括模块开关、存储只读这些
/// 横切门状态。这类成员只在声明处打一次 [rawPrefAccess]，别处不再抄名单：
/// - `fushi_ops_gate_reads` 把引用到带标记成员（或它在子类 / 实现类里的覆写）的每一处
///   都当成一次偏好直读；
/// - `fushi_raw_pref_access` 反过来守声明面不漂：一个成员体内按调用方能左右的键（参数、
///   实例状态派生的键）或不带键地读原语、又把结果交还调用方（返回类型不是 `void`），
///   它自己就成了原语读取面，必须带标记。
///
/// 打在类上表示「这个类型的值本身就是整表读取句柄」（drift 的偏好表定义 `Preferences`：
/// 拿到 `db.preferences` 就能 `select` 整表）。
///
/// 只按键写入（`setPref` / `removePref`）、只读固定字面量键的类型化访问器
/// （`bool get autoSearchEnabled => getPref('auto_search')`）不带标记。
library;

/// 偏好原语读取面的标记，见库注释。
const RawPrefAccess rawPrefAccess = RawPrefAccess._();

/// [rawPrefAccess] 的类型；只有这一个实例。
final class RawPrefAccess {
  const RawPrefAccess._();
}
