import 'package:flutter/widgets.dart';

import 'package:fushi/src/utils/state_resource_scope.dart';

/// [listenable] 通知时重取 [select]，**值变了**才重建 [builder] 的子树。
///
/// 高频通知源（正文滚动时的字数进度）里只有很少几次会改变某块 chrome 的内容（同一
/// xhtml 里跨过目录锚点 → 顶栏章名换一条）：那块 chrome 用它订阅，而不是每次通知都
/// 重建。父级重建时照常按最新值重建。与设计系统无关，自身不画任何东西。
class ListenableSelector<T> extends StatefulWidget {
  const ListenableSelector({
    super.key,
    required this.listenable,
    required this.select,
    required this.builder,
  });

  final Listenable listenable;
  final T Function() select;
  final Widget Function(BuildContext context, T value) builder;

  @override
  State<ListenableSelector<T>> createState() => _ListenableSelectorState<T>();
}

class _ListenableSelectorState<T> extends State<ListenableSelector<T>>
    with StateResourceScope<ListenableSelector<T>> {
  late T _built;

  @override
  void initState() {
    super.initState();
    listenTo(widget.listenable, _onChanged, slot: #listenable);
  }

  @override
  void didUpdateWidget(ListenableSelector<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.listenable, widget.listenable)) return;
    listenTo(widget.listenable, _onChanged, slot: #listenable);
  }

  void _onChanged() {
    if (widget.select() != _built) setState(() {});
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _built = widget.select());
}
