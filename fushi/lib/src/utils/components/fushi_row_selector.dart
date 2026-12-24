import 'package:flutter/widgets.dart';

import 'package:fushi/src/utils/state_resource_scope.dart';

/// 长列表里「当前行高亮」这类状态的按行订阅：每行只订自己要画的那几个值，[changes] 通知时用 [select] 重读，
/// 值没变就不重建。
///
/// 列表自己不为这类状态 `setState`——那会让视口里每一行都重建，还会让带 `itemExtentBuilder` 的列表把整表
/// 行高重算一遍；当前句 / 当前曲一变，真正要重画的只有旧的那行和新的那行。
///
/// 父级重建时（行内容、主题、列表结构变了）照常重建：[builder] 闭包里的其它输入可能已经变了。
///
/// 只管订阅与重建范围，不画任何东西，与设计系统无关。
class FushiRowSelector<S> extends StatefulWidget {
  const FushiRowSelector({
    super.key,
    required this.changes,
    required this.select,
    required this.builder,
  });

  /// 任何可能改变 [select] 结果的东西变了就通知；通知可以很频繁。
  final Listenable changes;

  /// 这一行此刻要画的状态。按值比较，多个值用 record。
  final S Function() select;

  final Widget Function(BuildContext context, S state) builder;

  @override
  State<FushiRowSelector<S>> createState() => _FushiRowSelectorState<S>();
}

class _FushiRowSelectorState<S> extends State<FushiRowSelector<S>>
    with StateResourceScope<FushiRowSelector<S>> {
  late S _state = widget.select();

  @override
  void initState() {
    super.initState();
    listenTo(widget.changes, _changed, slot: #changes);
  }

  @override
  void didUpdateWidget(FushiRowSelector<S> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.changes != widget.changes) {
      listenTo(widget.changes, _changed, slot: #changes);
    }
    _state = widget.select();
  }

  void _changed() {
    final S next = widget.select();
    if (next != _state) setState(() => _state = next);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _state);
}

/// 列表持有的「行状态变了」信号，给 [FushiRowSelector.changes] 用：列表改完自己的字段后 [notify]。
class FushiRowSignal extends ChangeNotifier {
  void notify() => notifyListeners();
}

/// 此刻挂载着的行，按行的键查它的 [BuildContext]（滚动到某行、量某行的位置）。
///
/// 用它而不是给当前行换一个 [GlobalKey]：行的 key 一翻，整行就卸载重挂，行内状态和进行中的动画都丢。
class FushiMountedRows<K> {
  final Map<K, BuildContext> _rows = <K, BuildContext>{};

  /// [row] 此刻的 context；没挂载（在视口外）时 null。
  BuildContext? contextOf(K row) => _rows[row];
}

/// 把 [child] 登记成 [rows] 里的 [row]，卸载时注销。
class FushiMountedRow<K> extends StatefulWidget {
  const FushiMountedRow({
    super.key,
    required this.rows,
    required this.row,
    required this.child,
  });

  final FushiMountedRows<K> rows;
  final K row;
  final Widget child;

  @override
  State<FushiMountedRow<K>> createState() => _FushiMountedRowState<K>();
}

class _FushiMountedRowState<K> extends State<FushiMountedRow<K>> {
  @override
  void initState() {
    super.initState();
    widget.rows._rows[widget.row] = context;
  }

  @override
  void didUpdateWidget(FushiMountedRow<K> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.rows, widget.rows) && oldWidget.row == widget.row) {
      return;
    }
    _release(oldWidget);
    widget.rows._rows[widget.row] = context;
  }

  /// 同一个键可能已经被新挂上的行占了（列表重排时先挂后卸），只注销自己那份。
  void _release(FushiMountedRow<K> from) {
    if (identical(from.rows._rows[from.row], context)) {
      from.rows._rows.remove(from.row);
    }
  }

  @override
  void dispose() {
    _release(widget);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
