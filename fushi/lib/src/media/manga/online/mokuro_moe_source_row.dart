// 用户自己填地址的 Mokuro 目录站在「来源」视图里的一行；没填地址就不出现（安装包不带
// 任何站点，地址在「设置 › 漫画 › 在线目录」填）。
//
// BUG-1431：它此前挂在「本地扫描根」一节里（和 Fushi 互联并排），但它
// 是个网站、不是扫描根。用户口径：「mokuro 不应该单独显示，应该和漫画扩展同一
// 层级」。现在它和扩展提供的在线源同处一张列表，长得也一样（名字、地址、行尾
// 开关），开关语义也一样：**关掉就不出现在「浏览」里**。
//
// 值走偏好 `manga_online_catalog_enabled`（默认 true，保持既有行为）。
// `PreferencesRepository` 写完会 notifyListeners，`AppModel` 转发，所以这里
// `appProvider.select` 就能让「来源」与「浏览」两个视图同步——「浏览」在库页壳
// 里是 Offstage 保活的，不靠 provider 通知它永远不会重建。

import 'dart:async';

import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/online/mokuro_moe_client.dart'
    show normalizeMokuroMoeBaseUrl;
import 'package:fushi/src/media/online/host/online_source_host.dart'
    show OnlineSourceTally;
import 'package:fushi/src/media/online/installed_online_source_row.dart';
import 'package:fushi/src/models/app_model.dart';

/// Mokuro 目录是否参与漫画浏览：填了地址且没关掉（偏好已装载：漫画浏览只在初始化
/// 完成后的界面里出现）。
bool isMokuroMoeSourceEnabled(AppModel appModel) {
  final PreferencesRepository prefs = appModel.prefsRepo;
  return prefs.mangaOnlineCatalogEnabled && isMokuroMoeSiteConfigured(prefs);
}

/// 用户填没填目录站地址。没填时「来源」里不摆这一行，也不算进列表的分组与计数。
bool isMokuroMoeSiteConfigured(PreferencesRepository prefs) =>
    normalizeMokuroMoeBaseUrl(prefs.mangaOnlineCatalogBaseUrl).isNotEmpty;

/// 「已装来源」里这一行的计数：没填地址不算。
OnlineSourceTally mokuroMoeSourceTally(PreferencesRepository prefs) => (
  total: isMokuroMoeSiteConfigured(prefs) ? 1 : 0,
  enabled: prefs.mangaOnlineCatalogEnabled && isMokuroMoeSiteConfigured(prefs)
      ? 1
      : 0,
);

/// 见文件头：与扩展源行同一形态（[InstalledOnlineSourceRow]），排在「其他」最前
/// （不在扩展宿主里，没有排序 / 置顶 / 清数据）。
class MokuroMoeSourceRow extends ConsumerWidget {
  const MokuroMoeSourceRow({required this.place, super.key, this.onOpen});

  /// 源名与语言：列表的搜索 / 筛选也用它们。
  static String get sourceName => t.mihon_source_browse_mokuro;
  static const String sourceLanguage = 'ja';

  final InstalledRowPlace place;

  /// 点行进它的目录；为 null 时行不可点。与扩展源行同一口径：
  /// 关掉的源不可点。
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool enabled = ref.watch(
      appProvider.select(isMokuroMoeSourceEnabled),
    );
    final String baseUrl = ref.watch(
      preferencesRepositoryProvider.select(
        (PreferencesRepository p) => p.mangaOnlineCatalogBaseUrl,
      ),
    );
    return InstalledOnlineSourceRow(
      index: place.index,
      count: place.count,
      rowKey: const ValueKey<String>('mokuro_moe_source_row'),
      title: sourceName,
      enabled: enabled,
      onEnabledChanged: (bool value) => unawaited(
        ref
            .read(preferencesRepositoryProvider)
            .setMangaOnlineCatalogEnabled(value),
      ),
      language: onlineSourceLanguageLabel(sourceLanguage),
      detail: _siteLabel(normalizeMokuroMoeBaseUrl(baseUrl)),
      onOpen: onOpen,
    );
  }

  /// 副标题只显示站点 host（与扩展源的包名 / 站点同一层级），解析不出 host 的
  /// 自定义地址原样显示。
  static String _siteLabel(String baseUrl) {
    final String host = Uri.tryParse(baseUrl.trim())?.host ?? '';
    return host.isEmpty ? baseUrl : host;
  }
}
