/// 悬浮球车道：让「居中的文字内容页」避开全局悬浮球。
///
/// 悬浮球（`AppFloatingBallHost`）是盖在所有页面之上的全局层，只停靠左 / 右边
/// （[ReaderFloatingBallDock]），展开后按钮在球正上方竖排、同在这条边缘的竖轴上。
/// 页面自己的居中正文（加载失败 / 资源缺失 / 加载中）若横向铺满窗口，球一展开就压在
/// 文字尾部（反馈 MYzHRNXJXN：iOS 横屏，失败原因被右侧按钮盖住）。
///
/// 这里把「球的占位」收成一个单一来源：[kFloatingBallLaneWidth] = 用户可调的最大球径
/// + 球距视口边的留白，两侧都让（停靠边是用户随时可改的偏好），再叠系统 inset
/// （[SafeArea]，与球的活动视口同口径）。与设计系统无关，纯布局。
library;

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/reader/reader_floating_ball.dart';

/// 每侧为悬浮球让出的横向宽度（最大球径 + 距边留白）。
const double kFloatingBallLaneWidth =
    kReaderFloatingBallMaxSize + kReaderFloatingBallMargin;

/// 给居中的正文让出两侧悬浮球车道并避开系统 inset。
class FloatingBallLane extends StatelessWidget {
  const FloatingBallLane({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: kFloatingBallLaneWidth),
        child: child,
      ),
    );
  }
}
