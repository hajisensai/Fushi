import 'package:flutter/widgets.dart';
import 'package:fushi/src/pages/implementations/media_discovery_page.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';

/// 从别处点进一台服务器（OPDS、Jellyfin 书籍库）的目录：统一发现页直接落在这个来源上，外面
/// 套一层给返回键的页头。下钻、搜索、下载入队、自动入库都在发现页里。外观由脚手架按设计系统给。
class MediaDiscoverySourcePage extends StatelessWidget {
  const MediaDiscoverySourcePage({
    required this.title,
    required this.kinds,
    required this.sourceId,
    super.key,
  });

  final String title;
  final List<DiscoveryMediaKind> kinds;
  final String sourceId;

  @override
  Widget build(BuildContext context) => FushiPageScaffold(
    masthead: true,
    title: title,
    // 不叠放：MediaDiscoveryPage 自带 FushiFloatingChromeOverlay 搜索 / 面包屑工具区，脚手架不下发
    // 浮动工具区作用域时它退化成竖排，叠到页头底下工具区会被胶囊盖住。
    extendBodyBehindHeader: false,
    body: MediaDiscoveryPage(kinds: kinds, initialSourceId: sourceId),
  );
}
