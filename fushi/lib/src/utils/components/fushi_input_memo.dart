import 'package:flutter/widgets.dart';
import 'package:fushi/i18n/strings.g.dart';

/// 页面里的一块：[inputs] 按值没变就沿用上次建好的子树，父级重建也不重建它。
///
/// 给「一处订齐数据、分成许多块画」的页面用：数据每写一次就整份换新对象，多数块画的东西并没变。与按行订阅
/// （`FushiRowSelector`）的分工：那个由通知驱动、父级重建时照常重建；这个相反，只挡父级重建。
///
/// [builder] 里读的每一项都要在 [inputs] 里（漏一项 = 那一项变了这块不更新），回调则要自己取最新状态、不捕获数据。
/// 主题、媒体查询等从 [builder] 的 `context` 取，变了照常重建；界面语言变了也重建。列表与 map 逐项比内容。
///
/// 只管重建范围，不画任何东西，与设计系统无关。
class FushiInputMemo extends StatefulWidget {
  const FushiInputMemo({
    super.key,
    required this.inputs,
    required this.builder,
  });

  final List<Object?> inputs;
  final WidgetBuilder builder;

  /// 两份输入按值是否相同。
  static bool sameInputs(Object? a, Object? b) {
    if (identical(a, b)) return true;
    if (a is List<Object?> && b is List<Object?>) {
      if (a.length != b.length) return false;
      for (int i = 0; i < a.length; i++) {
        if (!sameInputs(a[i], b[i])) return false;
      }
      return true;
    }
    if (a is Map<Object?, Object?> && b is Map<Object?, Object?>) {
      if (a.length != b.length) return false;
      for (final MapEntry<Object?, Object?> e in a.entries) {
        if (!b.containsKey(e.key) || !sameInputs(e.value, b[e.key])) {
          return false;
        }
      }
      return true;
    }
    return a == b;
  }

  @override
  State<FushiInputMemo> createState() => _FushiInputMemoState();
}

class _FushiInputMemoState extends State<FushiInputMemo> {
  final FushiWidgetMemo<Widget> _memo = FushiWidgetMemo<Widget>();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _memo.clear();
  }

  @override
  void reassemble() {
    super.reassemble();
    _memo.clear();
  }

  @override
  Widget build(BuildContext context) =>
      _memo.of(widget.inputs, () => widget.builder(context));
}

/// [FushiInputMemo] 的核心，单独给「外层按类型认」的 widget 用（如页面骨架认 `FushiStaticMasthead` 页头，包一层就认
/// 不出来了）：由页面 State 持有一格，输入没变就交回同一个实例，框架遇到同一个实例不重建它的子树。
///
/// 直接用时没有自己的 `context`：[of] 的 `build` 从外面的 `context` 读的主题等也要放进输入。
class FushiWidgetMemo<W extends Widget> {
  W? _built;
  List<Object?> _inputs = const <Object?>[];
  AppLocale? _locale;

  W of(List<Object?> inputs, W Function() build) {
    final W? last = _built;
    if (last != null &&
        _locale == LocaleSettings.currentLocale &&
        FushiInputMemo.sameInputs(_inputs, inputs)) {
      return last;
    }
    _inputs = inputs;
    _locale = LocaleSettings.currentLocale;
    return _built = build();
  }

  void clear() => _built = null;
}
