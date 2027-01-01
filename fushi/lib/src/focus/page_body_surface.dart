import 'package:flutter/widgets.dart';

/// 阅读页正文的原生表面（小说 / 歌词 / 漫画 WebView）不作 Tab 的停靠点。
///
/// 这些页面的键盘归正文的 FocusNode（`PageFocusOwnership`），WebView 只是它的画面。
/// 插件给 WebView 自带一个铺满整页的焦点节点：Tab 先落到它上面，Linux 上它把所有按键
/// 交给网页、Tab 再也出不来；Windows 上原生窗口拿走系统键盘焦点。两种都走不到横幅、
/// 工具栏上的按钮。这里只把它排出遍历：点进去、代码里请求焦点照旧。
///
/// 纯焦点结构，不画东西，与设计系统无关。
class PageBodySurface extends StatelessWidget {
  const PageBodySurface({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    descendantsAreTraversable: false,
    includeSemantics: false,
    child: child,
  );
}
