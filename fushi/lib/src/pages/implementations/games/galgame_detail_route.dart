import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart'
    show adaptivePageRoute;

/// Apple 首页首卡 / 货架封面 → 详情封面的共享元素 tag。只有从那里发起的推入才给
/// 详情页传这个 tag（见 `GalgameDetailPage.coverHeroTag`）：游戏库等别处打开详情
/// 不带 tag，不会和首页常驻（IndexedStack 里藏着也算）的封面配对飞行。
String galgameCoverHeroTag(String gameId) => 'galgame-cover-$gameId';

/// 封面共享元素的飞行替身：两个方向都画详情一侧的封面。
Widget galgameCoverFlightShuttle(
  BuildContext flightContext,
  Animation<double> animation,
  HeroFlightDirection direction,
  BuildContext fromHeroContext,
  BuildContext toHeroContext,
) {
  final Hero detailHero =
      (direction == HeroFlightDirection.push
              ? toHeroContext.widget
              : fromHeroContext.widget)
          as Hero;
  return detailHero.child;
}

/// 游戏详情的推入（按设计系统分派的同一个入口，[adaptivePageRoute]）：
/// Apple（Cupertino）走主题层的 iOS 推入转场（iOS 右滑返回、减弱动效时淡入），
/// 发起处封面挂着 [galgameCoverHeroTag] 的 Hero 时由详情页的同 tag 封面接住、
/// 作为共享元素飞过去（拍板点 8）；M3E 是 MaterialPageRoute。
Future<T?> pushGalgameDetail<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) => Navigator.of(
  context,
).push<T>(adaptivePageRoute<T>(context: context, builder: builder));
