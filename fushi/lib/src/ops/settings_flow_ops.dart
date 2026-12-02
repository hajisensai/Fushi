import 'package:fushi/src/ops/settings_flow_ops_browser_extension.dart';
import 'package:fushi/src/ops/settings_flow_ops_content_language.dart';
import 'package:fushi/src/ops/settings_flow_ops_custom_themes.dart';
import 'package:fushi/src/ops/settings_flow_ops_dialogs.dart';
import 'package:fushi/src/ops/settings_flow_ops_dict_style.dart';
import 'package:fushi/src/ops/settings_flow_ops_discovery.dart';
import 'package:fushi/src/ops/settings_flow_ops_font_catalog.dart';
import 'package:fushi/src/ops/settings_flow_ops_media_tracking.dart';
import 'package:fushi/src/ops/settings_flow_ops_storage.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/sync/plex_settings_widget.dart'
    show plexAccountSignInFlowOps;

/// 设置行 / 设置页打开的对话框、独立编辑页、数据视图里的操作在控制通道
/// （`fushi_cli config get|set|run|items`）上的入口——「流程入口」。
///
/// 它们不是设置行：发现新版本后的下载 / 安装、音频来源列表、字体库、自定义
/// 主题、存储明细、追踪映射……界面是对话框或自绘编辑器，不在 schema 的行树里
/// 渲染，也不进设置搜索与伴屏。控制通道索引把它们挂在**拥有者**之下：面包屑
/// 接在拥有者后面、可见性随拥有者（含所在分组 / 分类的门控）。
///
/// 这里只登记「拥有者 → 入口」，面包屑与可见性不再手抄（旧的
/// `ops/ctl_settings_body_*.dart` / `CtlBodyPage` 各写一份，平台门控与分区路径随
/// 页面改动就漂移）。拥有者必须是 schema 里真实存在的行 / 分类，守卫
/// `test/ops/settings_flow_ops_index_test.dart`。
///
/// 能画成设置行的值 / 动作不许登记在这里，直接写成 schema 行（架构重构 O3）：
/// 「点开选择器选一个值」的行把值声明在行自己的 `cliValue` 上。登记表与条目里
/// 的 `cliValue` 由 `test/settings/settings_single_declaration_ratchet_test.dart`
/// 按相等清单钉住，新增入口必须显式改清单。
/// 流程入口住在操作层（本目录），设置 schema 不 import 它们：依赖方向保持
/// 「控制通道 → 设置 schema」，执行体不进 UI 的 import 环。
@writesSyncKernelTable
const Map<String, List<SettingsItem> Function()> _rowFlowOps =
    <String, List<SettingsItem> Function()>{
      'system.check_update_now': appUpdateFlowOps,
      'sync.compare': syncCompareFlowOps,
      'lookup.audio_sources': audioSourcesFlowOps,
      'video.player.shaders': videoShaderFlowOps,
      'appearance.app_icon.cli.icon': appIconFlowOps,
      'appearance.theme': customThemesFlowOps,
      'appearance.font_catalog': fontCatalogFlowOps,
      'appearance.content_language': defaultContentLanguageFlowOps,
      'lookup.ime_language': lookupImeLanguageFlowOps,
      'lookup.custom_css': dictStyleFlowOps,
      'local_services.browser_extension': browserExtensionFlowOps,
      'services.media_server.plex': plexAccountSignInFlowOps,
      'services.discovery_sources': discoverySourcesFlowOps,
      'services.opds_servers': opdsServerFlowOps,
      'services.alist_sites': alistSiteFlowOps,
      'services.audiobookshelf_servers': audiobookshelfServerFlowOps,
    };

/// 正文是数据视图（不是一列设置项）的分类：入口挂在分类本身之下。
@writesSyncKernelTable
const Map<SettingsDestinationId, List<SettingsItem> Function()> _pageFlowOps =
    <SettingsDestinationId, List<SettingsItem> Function()>{
      SettingsDestinationId.storage: storageFlowOps,
      SettingsDestinationId.mediaTracking: mediaTrackingFlowOps,
    };

/// 拥有者行 [rowId] 的流程入口；没有就是空表。
@writesSyncKernelTable
List<SettingsItem> settingsRowFlowOps(String rowId) =>
    _rowFlowOps[rowId]?.call() ?? const <SettingsItem>[];

/// 顶层分类 [id] 的流程入口（只挂在顶层分类上：子页共用父分类的 id）。
@writesSyncKernelTable
List<SettingsItem> settingsPageFlowOps(SettingsDestinationId id) =>
    _pageFlowOps[id]?.call() ?? const <SettingsItem>[];

/// 登记过的拥有者（守卫逐个核对它们在 schema 里真实存在）。
@writesSyncKernelTable
Iterable<String> get settingsFlowOpRowOwners => _rowFlowOps.keys;
@writesSyncKernelTable
Iterable<SettingsDestinationId> get settingsFlowOpPageOwners =>
    _pageFlowOps.keys;

/// 流程入口在控制通道面包屑里接在哪个名字后面：拥有者行的标题（自绘行用搜索
/// 标题，都没有就用 id）。控制通道索引与凭据地址分组共用。
String settingsFlowOwnerLabel(SettingsItem owner) {
  if (owner.title.isNotEmpty) return owner.title;
  if (owner is SettingsCustomItem && (owner.searchTitle ?? '').isNotEmpty) {
    return owner.searchTitle!;
  }
  return owner.id;
}
