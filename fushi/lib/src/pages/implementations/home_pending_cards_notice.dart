/// 首页「有卡还没发到 Anki」提醒（反馈 f-HOLYvC4T）：待发队列里有卡时在首页顶部出现一条，
/// 点开进待发卡片列表，可以关掉；队列空了自己消失，不占地方。已经把「待发卡片」小组件放上
/// 首页的人不再提醒第二遍。
///
/// 只管画与关闭规则，张数由首页订阅后传进来（与 `HomePendingCardsPanel` 同一分工，不连制卡链）。
/// 外观与动效在 [HomeNoticeBanner]。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/home_notice_banner.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

class HomePendingCardsNotice extends StatefulWidget {
  const HomePendingCardsNotice({
    super.key,
    required this.count,
    required this.widgetPlaced,
    required this.onOpen,
  });

  /// 待发张数；null = 还没读到（不提醒，也不动关闭记录）。
  final int? count;

  /// 首页这份布局里已经有「待发卡片」小组件。
  final bool widgetPlaced;
  final VoidCallback onOpen;

  /// 测试复位进程级关闭记录。
  @visibleForTesting
  static void debugResetDismissed() => _dismissal.debugReset();

  static final HomeNoticeDismissal _dismissal = HomeNoticeDismissal();

  @override
  State<HomePendingCardsNotice> createState() => _HomePendingCardsNoticeState();
}

class _HomePendingCardsNoticeState extends State<HomePendingCardsNotice> {
  HomeNoticeDismissal get _dismissal => HomePendingCardsNotice._dismissal;

  @override
  void initState() {
    super.initState();
    _observe();
  }

  @override
  void didUpdateWidget(HomePendingCardsNotice oldWidget) {
    super.didUpdateWidget(oldWidget);
    _observe();
  }

  void _observe() {
    final int? count = widget.count;
    if (count != null) _dismissal.observe(count);
  }

  @override
  Widget build(BuildContext context) {
    final int count = widget.count ?? 0;
    return HomeNoticeBanner(
      id: 'home-pending-cards-notice',
      visible: !widget.widgetPlaced && _dismissal.shows(count),
      count: count,
      icon: FushiIcons.cloudUpload,
      title: t.anki_pending_mines_title,
      summary: t.home_pending_cards_notice,
      maxLines: 2,
      onOpen: widget.onOpen,
      onDismiss: () => setState(() => _dismissal.dismiss(count)),
    );
  }
}
