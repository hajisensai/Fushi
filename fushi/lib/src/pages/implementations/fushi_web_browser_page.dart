import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FlutterView;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/prefs/pref_providers.dart'
    show activeStatCalendarReader;
import 'package:fushi/src/media/playback_route_marks.dart';
import 'package:fushi/src/focus/webview_key_bridge.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_lookup.dart';
import 'package:fushi/src/pages/implementations/web_browser/web_browser_address_bar.dart';
import 'package:fushi/src/pages/implementations/web_browser/web_browser_layout.dart';
import 'package:fushi/src/pages/implementations/web_browser/web_browser_menus.dart';
import 'package:fushi/src/pages/implementations/web_browser/web_browser_routes.dart';
import 'package:fushi/src/pages/implementations/web_browser/web_browser_tab_lists.dart';
import 'package:fushi/src/pages/implementations/web_browser/web_browser_settings_page.dart';
import 'package:fushi/src/settings/settings_schema_web_browser.dart';
import 'package:fushi/src/stats/study_cover_tracker.dart';
import 'package:fushi/src/shortcuts/gamepad_forwarding_action.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart'
    show GamepadButtonIntent, focusedEditableText, resolveSurfaceGamepadButton;
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/shortcuts/surface_shortcut_dispatch.dart'
    show SurfaceShortcutHit, resolveSurfaceShortcut;
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart'
    show FushiM3eShape;
import 'package:fushi/src/utils/components/fushi_desktop_title_bar.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show FushiFloatingChromeInset;
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show
        ShellContentLayout,
        shellContentLayoutOf,
        shellRedesignActive,
        shellShape;
import 'package:fushi/src/utils/components/fushi_cover_block.dart'
    show FushiCoverBlockColors;
import 'package:fushi/src/utils/components/fushi_poster_block.dart'
    show FushiPosterBlock, FushiPosterText, fushiPosterColors, fushiPosterHue;
import 'package:fushi/src/utils/components/shelf_card_widgets.dart'
    show shelfCoverCard;
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/web_browser/web_browser_chrome_colors.dart';
import 'package:fushi/src/web_browser/data/web_browser_store.dart';
import 'package:fushi/src/web_browser/data/web_browser_store_provider.dart';
import 'package:fushi/src/web_browser/data/web_feeds_account_provider.dart';
import 'package:fushi/src/web_browser/features/study/web_card_source.dart';
import 'package:fushi/src/web_browser/features/web_browser_feature.dart';
import 'package:fushi/src/web_browser/features/web_browser_features.dart';
import 'package:fushi/src/web_browser/tab_view/web_browser_error_view.dart';
import 'package:fushi/src/web_browser/tab_view/web_browser_find_bar.dart';
import 'package:fushi/src/web_browser/tab_view/web_browser_page_settings.dart';
import 'package:fushi/src/web_browser/tab_view/web_browser_tab_actions.dart';
import 'package:fushi/src/web_browser/tab_view/web_browser_tab_view.dart';
import 'package:fushi/src/web_browser/tabs/web_browser_tab.dart';
import 'package:fushi/src/web_browser/tabs/web_browser_tab_host.dart';
import 'package:fushi/src/web_browser/tabs/web_browser_tabs_controller.dart';
import 'package:fushi/src/web_browser/web_browser_fullscreen.dart';
import 'package:fushi/src/web_browser/web_browser_prefs.dart';
import 'package:fushi/src/media/video/web_video_sites.dart'
    show webVideoSitesAvailable;
import 'package:fushi/src/web_browser/web_browser_site_launch.dart';
import 'package:fushi/src/web_browser/web_browser_sites.dart';

import 'package:fushi/src/web_browser/web_browser_suggestions.dart';

import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';
export 'package:fushi/src/pages/implementations/web_browser/web_browser_layout.dart';

/// 站点书签（偏好 `web_browser_sites`），入口页与新标签页起始页共用同一份解析。
List<WebBrowserSite> _loadWebBrowserSites(AppModel appModel) =>
    webBrowserSitesOf(appModel.prefsRepo.webBrowserSitesJson);

/// 全屏浏览页（[FushiWebBrowserPage]）的路由：所有推浏览页的入口（入口页、视频站点
/// 入口）都经这一处建路由。
///
/// 整页包 [FushiAppUiScaleNeutralizer]（与阅读器 / 漫画 / 网页漫画等 WebView 页同一
/// 写法）：不包时 WebView 先按「界面大小」缩小后的画布排版、再被整体放大，网页发软
/// （实测 1.12 倍界面缩放下 innerWidth=367、屏宽 411dp）。中和层在路由层包在页面外，
/// 页面 State.context、查词弹窗层与 WebView 落在同一套净缩放=1 的坐标里。
Route<void> fushiWebBrowserRoute(BuildContext context, String url) =>
    adaptivePageRoute<void>(
      context: context,
      builder: (BuildContext _) => FushiAppUiScaleNeutralizer(
        child: FushiWebBrowserPage(initialUrl: url),
      ),
    );

/// 推出全屏浏览页（[FushiWebBrowserPage]）。它是独立子页：盖住首页外壳的主导航
/// 底栏 / 侧栏，网页独占整屏，退出回到入口页。
Future<void> openFushiWebBrowser(BuildContext context, Uri url) => Navigator.of(
  context,
).push<void>(fushiWebBrowserRoute(context, url.toString()));

/// 「浏览器」模块里通用浏览子页的入口：地址栏 + 站点网格。
///
/// 只是入口，不挂 WebView：打开任何地址都推全屏的 [FushiWebBrowserPage]（用户
/// 2026-10-19「这个页面应该是独立的子页面，底栏不应该再继续原样显示」——旧版把
/// WebView 嵌在模块页里，底栏与「阅读本章」FAB 叠在网页上互相遮挡）。
///
/// [hostedByHub] 为 true（「浏览器」模块 [WebHubPage] 的子页）时本页不画页头：
/// 「标题胶囊 + 子页页签」那一行由宿主统一画、叠在本页上，正文从它下方开始
/// （[FushiFloatingChromeInset]）。false（独立挂载，如组件测试）时 MD3 不画页头、
/// 地址栏就是顶部锚点，Apple 保留 iOS 根页的左对齐大标题。
class FushiWebBrowserHomePage extends ConsumerStatefulWidget {
  const FushiWebBrowserHomePage({this.hostedByHub = false, super.key});

  /// 是否作 [WebHubPage] 的子页（页头由宿主画）。
  final bool hostedByHub;

  @override
  ConsumerState<FushiWebBrowserHomePage> createState() =>
      _FushiWebBrowserHomePageState();
}

class _FushiWebBrowserHomePageState
    extends ConsumerState<FushiWebBrowserHomePage> {
  final TextEditingController _address = TextEditingController();
  final FocusNode _addressFocus = FocusNode(debugLabel: 'web-browser-address');
  late List<WebBrowserSite> _sites;

  AppModel get _appModel => ref.read(appProvider);

  @override
  void initState() {
    super.initState();
    _sites = _loadWebBrowserSites(_appModel);
    unawaited(_settleLegacyVideoSites());
  }

  /// 旧「视频站点」子页的自加站点并进来（一次性，见 [settleLegacyVideoSites]）。
  Future<void> _settleLegacyVideoSites() async {
    final List<WebBrowserSite> merged = await settleLegacyVideoSites(
      _appModel.prefsRepo,
      sitesJson: _appModel.prefsRepo.webBrowserSitesJson,
      writeSitesJson: _appModel.prefsRepo.setWebBrowserSitesJson,
    );
    if (mounted && merged.length != _sites.length) {
      setState(() => _sites = merged);
    }
  }

  @override
  void dispose() {
    _address.dispose();
    _addressFocus.dispose();
    super.dispose();
  }

  void _openAddress(String input) {
    final Uri? url = resolveWebBrowserInput(
      input,
      readWebBrowserSearchProvider(_appModel.prefsRepo),
    );
    if (url == null) return;
    unawaited(_open(url));
  }

  Future<void> _setSearchEngine(WebBrowserSearchProvider engine) async {
    await writeWebBrowserSearchProvider(_appModel.prefsRepo, engine);
    if (mounted) setState(() {});
  }

  /// 地址栏前导：当前搜索引擎，点开切换。
  Widget _buildEngineMenu(BuildContext context) {
    final WebBrowserSearchProvider current = readWebBrowserSearchProvider(
      _appModel.prefsRepo,
    );
    final List<WebBrowserSearchProvider> all = webBrowserSearchProviders(
      _appModel.prefsRepo,
    );
    return FushiOverflowMenu<String>(
      key: const ValueKey<String>('web-browser-search-engine'),
      tooltip: t.web_browser_search_engine,
      onSelected: (String value) {
        for (final WebBrowserSearchProvider p in all) {
          if (p.prefValue == value) unawaited(_setSearchEngine(p));
        }
      },
      items: <PopupMenuEntry<String>>[
        for (final WebBrowserSearchProvider engine in all)
          FushiPopupMenuItem<String>(
            value: engine.prefValue,
            label: engine.label,
            selected: engine.prefValue == current.prefValue,
          ),
      ],
      child: FushiSearchLeading(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const FushiIcon(FushiIcons.search),
            const SizedBox(width: 6),
            Text(current.label),
            const FushiIcon(FushiIcons.expandMore, size: 18),
          ],
        ),
      ),
    );
  }

  Future<void> _open(Uri url) async {
    _addressFocus.unfocus();
    _address.clear();
    await openFushiWebBrowser(context, url);
    // 浏览页里可能「加入站点」了：回来时按偏好重读。
    if (mounted) setState(() => _sites = _loadWebBrowserSites(_appModel));
  }

  /// 进浏览页：地址栏有内容时与回车同一套判据打开它（[_openAddress]），
  /// 空地址才只恢复上次的标签页（见 [FushiWebBrowserPage.initialUrl]）。
  Future<void> _enterBrowser() async {
    final String input = _address.text.trim();
    if (input.isNotEmpty) {
      _openAddress(input);
      return;
    }
    _addressFocus.unfocus();
    await Navigator.of(context).push<void>(fushiWebBrowserRoute(context, ''));
    if (mounted) setState(() => _sites = _loadWebBrowserSites(_appModel));
  }

  /// 点站点：一律进浏览器（用户只看到一个浏览器，`docs/specs/2026-11-01-one-browser.md`）。
  /// 标了「用 Fushi 播放本站视频」的站点，观看页由浏览器自动交给播放器层
  /// （[webBrowserSiteAutoPlays]）。
  Future<void> _openSite(WebBrowserSite site) => _open(site.url);

  Future<void> _saveSites(List<WebBrowserSite> next) async {
    setState(() => _sites = next);
    await _appModel.prefsRepo.setWebBrowserSitesJson(
      encodeWebBrowserSites(next),
    );
  }

  /// 手动添加 / 编辑站点（5wWlKU_Rir：以前只能先打开网页再「加入站点」，本机
  /// 服务这类地址也没法编辑）。两步输入：地址（与地址栏同一份判据
  /// [parseWebBrowserAddress]，不像网址不让确认）→ 名称（留空用域名）。
  /// [previous] 非 null 为编辑。返回 null = 取消。
  Future<WebBrowserSite?> _promptSite({WebBrowserSite? previous}) async {
    final String title = previous == null
        ? t.web_browser_site_new
        : t.web_browser_site_edit;
    final String? rawUrl = await showFushiTextInputDialog(
      context: context,
      title: title,
      labelText: t.web_browser_site_url,
      hintText: 'https://',
      initialValue: previous?.url.toString() ?? '',
      keyboardType: TextInputType.url,
      icon: FushiIcons.link,
      validator: (String value) =>
          value.isEmpty || parseWebBrowserAddress(value) != null
          ? null
          : t.web_browser_site_url_invalid,
    );
    if (rawUrl == null || !mounted) return null;
    final Uri? url = parseWebBrowserAddress(rawUrl);
    if (url == null) return null;
    final String? name = await showFushiTextInputDialog(
      context: context,
      title: title,
      labelText: t.web_browser_site_name,
      hintText: url.host,
      message: t.web_browser_site_name_hint,
      initialValue: previous?.name ?? '',
      allowEmpty: true,
    );
    if (name == null) return null;
    return WebBrowserSite(
      name: name.isEmpty ? url.host : name,
      url: url,
      openInPlayer:
          previous?.openInPlayer ??
          webBrowserSiteDefaultsToPlayer(
            url,
            playerAvailable: webVideoSitesAvailable(),
          ),
    );
  }

  Future<void> _addSite() async {
    final WebBrowserSite? site = await _promptSite();
    if (site == null || !mounted) return;
    await _saveSites(addWebBrowserSite(_sites, site));
  }

  Future<void> _editSite(WebBrowserSite site) async {
    final WebBrowserSite? next = await _promptSite(previous: site);
    if (next == null || !mounted) return;
    await _saveSites(replaceWebBrowserSite(_sites, site, next));
  }

  /// 长按 / 右键站点：切换「用 Fushi 播放」标记、编辑或移除。标记的含义与要不要给开关按
  /// [webBrowserSitePlayerModeOf]：有观看页形状的站点是「观看页自动交给播放器」，其它站点是
  /// 「工具栏一键用 Fushi 播放」，Netflix 总是交给播放器（不给开关），没有播放器层的平台不给。
  Future<void> _siteActions(WebBrowserSite site) async {
    final WebBrowserSitePlayerMode mode = webBrowserSitePlayerModeOf(site.url);
    final bool on = site.openInPlayer;
    final (String, String)? toggle = switch (mode) {
      WebBrowserSitePlayerMode.autoPlayWatchPages => (
        on ? t.web_browser_site_auto_play_off : t.web_browser_site_auto_play_on,
        t.web_browser_site_auto_play_hint,
      ),
      WebBrowserSitePlayerMode.toolbarShortcut => (
        on
            ? t.web_browser_site_toolbar_play_off
            : t.web_browser_site_toolbar_play_on,
        t.web_browser_site_toolbar_play_hint,
      ),
      WebBrowserSitePlayerMode.unavailable ||
      WebBrowserSitePlayerMode.always => null,
    };
    final _SiteAction? action = await showFushiChoiceDialog<_SiteAction>(
      context: context,
      title: site.name,
      options: <FushiChoiceOption<_SiteAction>>[
        if (toggle != null)
          FushiChoiceOption<_SiteAction>(
            value: _SiteAction.togglePlayer,
            label: toggle.$1,
            subtitle: on ? null : toggle.$2,
            icon: on ? FushiIcons.globe : FushiIcons.playCircle,
          ),
        FushiChoiceOption<_SiteAction>(
          value: _SiteAction.edit,
          label: t.web_browser_site_edit,
          icon: FushiIcons.edit,
        ),
        FushiChoiceOption<_SiteAction>(
          value: _SiteAction.remove,
          label: t.web_browser_site_remove,
          icon: FushiIcons.delete,
        ),
      ],
    );
    if (!mounted) return;
    switch (action) {
      case _SiteAction.togglePlayer:
        await _saveSites(
          replaceWebBrowserSite(
            _sites,
            site,
            site.copyWith(openInPlayer: !site.openInPlayer),
          ),
        );
      case _SiteAction.edit:
        await _editSite(site);
      case _SiteAction.remove:
        await _removeSite(site);
      case null:
        break;
    }
  }

  Future<void> _removeSite(WebBrowserSite site) async {
    final bool confirmed = await showFushiConfirmDialog(
      context: context,
      title: t.web_browser_site_remove,
      message: site.name,
      icon: FushiIcons.delete,
      destructive: true,
      nearTrigger: true,
    );
    if (!confirmed || !mounted) return;
    await _saveSites(removeWebBrowserSite(_sites, site));
  }

  Widget _buildAddressBar(BuildContext context) {
    return FushiSearchField(
      fieldKey: const ValueKey<String>('web-browser-address'),
      controller: _address,
      focusNode: _addressFocus,
      hintText: t.web_browser_search_hint,
      keyboardType: TextInputType.url,
      leading: _buildEngineMenu(context),
      size: FushiSearchFieldSize.large,
      onClear: _address.clear,
      onChanged: (String _) {},
      onSubmitted: _openAddress,
      // 「进入浏览器」是地址栏的尾部动作（iCf7dQzT-t）：有内容时打开它，空时
      // 只恢复上次的标签页（[_enterBrowser]）。MD3 是 tonal 圆钮（与词典页
      // 搜索栏尾部钮同形），Apple / 墨水屏不铺底。
      trailing: <Widget>[_buildEnterButton(context)],
    );
  }

  Widget _buildEnterButton(BuildContext context) {
    final _BrowserHomeStyle style = _BrowserHomeStyle.of(context);
    return FushiPressScale(
      child: FushiIconButton(
        key: const ValueKey<String>('web-browser-enter'),
        icon: FushiIcons.tab,
        tooltip: t.web_browser_enter,
        backgroundColor: style.enterButtonFill,
        enabledColor: style.onEnterButtonFill,
        constraints: style.enterButtonConstraints,
        padTouchTarget: true,
        onTap: () => unawaited(_enterBrowser()),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double page = tokens.spacing.page;
    // 正文从窗口顶端画起（脚手架默认叠放页头）：顶部让出「状态栏 + 页头」，
    // 作 hub 子页时再让出宿主叠在上面的工具栏行（独立挂载时为 0）。
    final double top =
        MediaQuery.paddingOf(context).top +
        FushiFloatingChromeInset.of(context);
    // 重设计外壳（墨水屏除外）：分区标题换粗大字；布局偏好不是「封面网格」时
    // 站点卡再换成色块卡（[_WebBrowserSiteBlock]），选了封面网格保留旧卡片。
    final bool redesign = shellRedesignActive(context);
    final bool blocks =
        shellContentLayoutOf(context) != ShellContentLayout.grid;
    return CustomScrollView(
      key: const ValueKey<String>('web-browser-site-list'),
      slivers: <Widget>[
        SliverPadding(
          padding: EdgeInsets.fromLTRB(page, top + tokens.spacing.gap, page, 0),
          sliver: SliverToBoxAdapter(child: _buildAddressBar(context)),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            page,
            page + 4,
            page,
            tokens.spacing.gap,
          ),
          sliver: SliverToBoxAdapter(
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    t.web_browser_sites_title,
                    // 重设计外壳：分区标题与库页分区同一档粗大字（设计稿
                    // `.secH b`）。
                    style: redesign
                        ? theme.textTheme.headlineSmall?.copyWith(
                            color: theme.colorScheme.onSurface,
                            fontWeight: FontWeight.w900,
                            letterSpacing: -0.5,
                          )
                        : theme.textTheme.titleSmall?.copyWith(
                            color: _BrowserHomeStyle.of(
                              context,
                            ).sectionTitleColor,
                            fontWeight: FontWeight.w600,
                          ),
                  ),
                ),
                FushiTextButton.icon(
                  key: const ValueKey<String>('web-browser-site-new'),
                  onPressed: () => unawaited(_addSite()),
                  icon: const FushiIcon(FushiIcons.add),
                  label: Text(t.web_browser_site_new),
                ),
              ],
            ),
          ),
        ),
        if (_sites.isEmpty)
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: page, vertical: 24),
            sliver: SliverToBoxAdapter(
              child: Text(
                t.web_browser_sites_empty,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          )
        else
          SliverPadding(
            padding: withBottomSafeInset(
              context,
              EdgeInsets.fromLTRB(page, 0, page, page),
            ),
            sliver: SliverGrid(
              gridDelegate: blocks
                  ? const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: _kSiteBlockMaxWidth,
                      mainAxisExtent: _kSiteBlockHeight,
                      mainAxisSpacing: _kSiteBlockSpacing,
                      crossAxisSpacing: _kSiteBlockSpacing,
                    )
                  : const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 200,
                      mainAxisExtent: 116,
                      mainAxisSpacing: 12,
                      crossAxisSpacing: 12,
                    ),
              delegate: SliverChildBuilderDelegate(
                fushiStaggeredItemBuilder(
                  (BuildContext context, int i) => blocks
                      ? _WebBrowserSiteBlock(
                          site: _sites[i],
                          onOpen: () => unawaited(_openSite(_sites[i])),
                          onActions: () => unawaited(_siteActions(_sites[i])),
                        )
                      : _WebBrowserSiteTile(
                          site: _sites[i],
                          onOpen: () => unawaited(_openSite(_sites[i])),
                          onActions: () => unawaited(_siteActions(_sites[i])),
                        ),
                ),
                childCount: _sites.length,
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return FushiPageScaffold(
      title: t.web_browser_title,
      masthead: false,
      // 作 hub 子页时页头由宿主画；独立挂载时 MD3 整条页头不画（见类注释），
      // Apple 走默认大标题。
      header: widget.hostedByHub ? const SizedBox.shrink() : null,
      materialHeader: const SizedBox.shrink(),
      // Builder：正文必须用脚手架内部的 context 读 MediaQuery——脚手架在那里
      // 把「状态栏 + 页头」写进 padding.top。直接用本页 context 读到的是脚手架
      // 上层的 0，地址栏会被悬浮页头盖住（2026-10-20 用户截图）。
      body: FushiEntranceScope(
        replayKey: _sites.length,
        child: Builder(builder: _buildBody),
      ),
    );
  }
}

/// 站点卡片长按 / 右键菜单的动作。
enum _SiteAction { togglePlayer, edit, remove }

/// 站点色块卡（重设计外壳）的最大宽、高与间距：间距与库页规整色块同一档
/// （`kFushiCoverBlockSpacing`）；块比库页矮——站点卡只有名字与地址。
const double _kSiteBlockMaxWidth = 320;
const double _kSiteBlockHeight = 168;
const double _kSiteBlockSpacing = 14;
const double _kSiteBlockRadius = 26;

/// 站点名首字（大写）；站点名与域名都空时给占位字，不让 `characters.first`
/// 在空串上抛 [StateError]。
String _siteInitial(String name) {
  final Characters chars = name.trim().characters;
  return chars.isEmpty ? '?' : chars.first.toUpperCase();
}

/// 站点色块卡（重设计外壳，与设计稿浏览页 `.box.src` 同一套语言）：按站点域名
/// 折叠色相（[fushiPosterHue]）取色的 [FushiPosterBlock]——与浏览 / 查词等页的
/// 海报色块同一套配色、站点名大字水印（悬停横移、RTL 镜像）与悬停抬升；块里是
/// 首字圆章 + 「交给 Fushi 播放」chip，底部是站点名大字与域名。点按 / 长按 /
/// 右键 / 焦点沿用 [shelfCoverCard]；信息与 [_WebBrowserSiteTile] 完全相同，只换
/// 视觉。
class _WebBrowserSiteBlock extends StatelessWidget {
  const _WebBrowserSiteBlock({
    required this.site,
    required this.onOpen,
    required this.onActions,
  });

  final WebBrowserSite site;
  final VoidCallback onOpen;
  final VoidCallback onActions;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final String trimmed = site.name.trim();
    final String name = trimmed.isEmpty ? site.url.host : trimmed;
    final String initial = _siteInitial(name);
    final String? playerBadge = switch (webBrowserSitePlayerModeOf(site.url)) {
      WebBrowserSitePlayerMode.always => t.web_browser_site_auto_play_on,
      WebBrowserSitePlayerMode.autoPlayWatchPages when site.openInPlayer =>
        t.web_browser_site_auto_play_on,
      WebBrowserSitePlayerMode.toolbarShortcut when site.openInPlayer =>
        t.web_browser_play_in_fushi,
      _ => null,
    };
    final FushiCoverBlockColors colors = fushiPosterColors(
      context,
      fushiPosterHue(site.url.host),
    );
    final BorderRadius radius = BorderRadius.circular(_kSiteBlockRadius);
    final TextStyle base = theme.textTheme.bodyMedium ?? const TextStyle();
    return shelfCoverCard(
      key: ValueKey<String>('web-browser-site-${site.url}'),
      borderRadius: radius,
      onTap: onOpen,
      onLongPress: onActions,
      onSecondaryTap: onActions,
      child: Semantics(
        label: name,
        button: true,
        excludeSemantics: true,
        child: FushiPosterBlock(
          watermark: name,
          colors: colors,
          watermarkFontSize: _kSiteBlockHeight * 0.62,
          watermarkStart: -6,
          radius: _kSiteBlockRadius,
          padding: const EdgeInsetsDirectional.fromSTEB(18, 16, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  // 首字圆章：不取网站 favicon（入口页不为几个字节去联网）。
                  SizedBox.square(
                    dimension: 44,
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        shape: shellShape(context, FushiM3eShape.smallRadius),
                        color: colors.accent,
                      ),
                      child: Center(
                        child: Text(
                          initial,
                          style: FushiPosterText.name
                              .on(base)
                              .copyWith(color: colors.container),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: playerBadge != null
                        ? Align(
                            alignment: AlignmentDirectional.centerEnd,
                            heightFactor: 1,
                            child: FushiTooltip(
                              message: playerBadge,
                              child: DecoratedBox(
                                key: ValueKey<String>(
                                  'web-browser-site-player-${site.url}',
                                ),
                                decoration: ShapeDecoration(
                                  shape: const StadiumBorder(),
                                  color: colors.onContainer.withValues(
                                    alpha: 0.12,
                                  ),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 4,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      FushiIcon(
                                        FushiIcons.playCircle,
                                        size: 14,
                                        color: colors.onContainer,
                                      ),
                                      const SizedBox(width: 4),
                                      Flexible(
                                        child: Text(
                                          playerBadge,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: FushiPosterText.badge
                                              .on(base)
                                              .copyWith(
                                                color: colors.onContainer,
                                              ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                ],
              ),
              const Spacer(),
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: FushiPosterText.section
                    .on(base)
                    .copyWith(
                      height: 1.1,
                      letterSpacing: -0.4,
                      color: colors.onContainer,
                    ),
              ),
              const SizedBox(height: 2),
              Text(
                site.url.host,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: FushiPosterText.meta
                    .on(base)
                    .copyWith(
                      fontWeight: FontWeight.w600,
                      color: colors.onContainer.withValues(alpha: 0.72),
                    ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 入口页与新标签页起始页共用的站点卡片。
class _WebBrowserSiteTile extends StatelessWidget {
  const _WebBrowserSiteTile({
    required this.site,
    required this.onOpen,
    this.onActions,
  });

  final WebBrowserSite site;
  final VoidCallback onOpen;
  final VoidCallback? onActions;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final _BrowserHomeStyle style = _BrowserHomeStyle.of(context);
    final String trimmed = site.name.trim();
    final String name = trimmed.isEmpty ? site.url.host : trimmed;
    final String initial = _siteInitial(name);
    final String? playerBadge = switch (webBrowserSitePlayerModeOf(site.url)) {
      WebBrowserSitePlayerMode.always => t.web_browser_site_auto_play_on,
      WebBrowserSitePlayerMode.autoPlayWatchPages when site.openInPlayer =>
        t.web_browser_site_auto_play_on,
      WebBrowserSitePlayerMode.toolbarShortcut when site.openInPlayer =>
        t.web_browser_play_in_fushi,
      _ => null,
    };
    return FushiCard(
      key: ValueKey<String>('web-browser-site-${site.url}'),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
      onTap: onOpen,
      onLongPress: onActions,
      onSecondaryTap: onActions,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          // 站点头像：首字母落在 tonal 圆里（Apple 用强调色淡底）。不取网站
          // favicon——入口页不为几个字节去联网。
          CircleAvatar(
            radius: 20,
            backgroundColor: style.avatarFill,
            foregroundColor: style.onAvatarFill,
            child: Text(
              initial,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const Spacer(),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tokens.type.listTitle,
                ),
              ),
              // 视频交给 Fushi 播放的站点：标题后挂一个播放图标（含义按
              // [webBrowserSitePlayerModeOf]：Netflix 总是、其它站点看标记；没有播放器层的平台不挂）。
              if (playerBadge != null)
                FushiTooltip(
                  message: playerBadge,
                  child: FushiIcon(
                    FushiIcons.playCircle,
                    key: ValueKey<String>(
                      'web-browser-site-player-${site.url}',
                    ),
                    size: 16,
                    color: theme.colorScheme.primary,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            site.url.host,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: tokens.type.listSubtitle,
          ),
        ],
      ),
    );
  }
}

/// 网页持焦时把浏览器快捷键交回 Dart 的键盘桥 handler 名。
const String _kKeyBridgeHandler = 'onWebBrowserShortcutKey';

/// 浏览器快捷键的键盘桥：作为一个内部功能挂到每个标签页（WebView 持焦时键只在
/// DOM 里，见 docs/agent/focus-ownership.md「键盘桥」）。键表见 [webBrowserKeyBridgeTokens]。
class _ShortcutKeyBridge extends WebBrowserFeature {
  _ShortcutKeyBridge({required this.registry, required this.onToken});

  final FushiShortcutRegistry registry;
  final void Function(WebBrowserTab tab, String token) onToken;

  /// 每个活 WebView 一份弹窗键开关的推送（[DictionaryPopupKeyBridgeSync]）。
  final Map<WebBrowserTab, DictionaryPopupKeyBridgeSync> _popupKeySyncs =
      <WebBrowserTab, DictionaryPopupKeyBridgeSync>{};

  @override
  String get id => 'shell-shortcut-key-bridge';

  @override
  List<UserScript> userScripts() {
    final ({List<String> keys, List<String> popupKeys}) tokens =
        webBrowserKeyBridgeTokens(registry);
    return <UserScript>[
      UserScript(
        groupName: 'fushi-web-browser-shortcuts',
        source: webViewKeyBridgeScript(
          handlerName: _kKeyBridgeHandler,
          keys: tokens.keys,
          popupKeys: tokens.popupKeys,
          stopPropagation: true,
        ),
        injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
      ),
    ];
  }

  @override
  void onWebViewCreated(WebBrowserTab tab, InAppWebViewController controller) {
    controller.addJavaScriptHandler(
      handlerName: _kKeyBridgeHandler,
      callback: (List<dynamic> args) {
        if (args.isNotEmpty && args.first is String) {
          onToken(tab, args.first as String);
        }
        return null;
      },
    );
    _popupKeySyncs.remove(tab)?.dispose();
    _popupKeySyncs[tab] = DictionaryPopupKeyBridgeSync(
      evaluate: (String source) =>
          controller.evaluateJavascript(source: source),
    );
  }

  @override
  Future<void> onLoadStop(
    WebBrowserTab tab,
    InAppWebViewController controller,
    Uri? url,
  ) async {
    // document-start 的键桥随每次导航重装，开关要按当前可见性补推。
    _popupKeySyncs[tab]?.documentReady();
  }

  @override
  void onWebViewDisposed(WebBrowserTab tab) =>
      _popupKeySyncs.remove(tab)?.dispose();

  @override
  void onTabClosed(WebBrowserTab tab) => _popupKeySyncs.remove(tab)?.dispose();

  @override
  void dispose() {
    for (final DictionaryPopupKeyBridgeSync sync in _popupKeySyncs.values) {
      sync.dispose();
    }
    _popupKeySyncs.clear();
  }
}

/// 浏览器键桥的两张键表（token 用 [InputBinding.bridgeToken] 而非 `serialize()`：小键盘键
/// （Ctrl+小键盘 + / - / 0）的持久化 token 是 `#<keyId>`，页内按 DOM code 拼出的 token
/// 永远对不上它）：
/// * [keys]：[ShortcutScope.webBrowser] 的全部键盘绑定，恒截获；
/// * [popupKeys]：查词弹窗自己四个动作的键（BUG-5968：网页持焦时弹窗的键也要回到 Dart，
///   按浏览器计划解析），**只在有可见弹窗时**截获——网页是第三方内容，弹窗没开时网站
///   照常收到这些组合键（默认 Ctrl+Enter）。已在 [keys] 里的不重复。
({List<String> keys, List<String> popupKeys}) webBrowserKeyBridgeTokens(
  FushiShortcutRegistry registry,
) {
  List<String> tokensOf(Iterable<ShortcutAction> actions) => <String>{
    for (final ShortcutAction action in actions)
      for (final InputBinding binding
          in registry.bindingsFor(action).keyboardBindings)
        binding.bridgeToken,
  }.toList(growable: false);
  final List<String> keys = tokensOf(
    ShortcutAction.actionsForScope(ShortcutScope.webBrowser),
  );
  return (
    keys: keys,
    popupKeys: tokensOf(
      ShortcutAction.actionsForScope(ShortcutScope.dictionaryPopup),
    ).where((String t) => !keys.contains(t)).toList(growable: false),
  );
}

/// app 内通用浏览器的全屏浏览页（五端），由入口页 [FushiWebBrowserHomePage] 经
/// [openFushiWebBrowser] 推出。多标签页：标签列表归 [WebBrowserTabsController]，
/// 每个标签页的 WebView 归 [WebBrowserTabView]，本页只是壳——摆放、chrome、菜单、
/// 快捷键与会话恢复。
///
/// 版式按窗口宽度分（[webBrowserShellLayout]，不看平台）：
/// - 窄窗口（竖屏）：底栏「后退 / 地址栏 / 查词 / 标签数 / ⋯」，标签数按钮打开全屏
///   标签页网格；往下滚收起成小地址条；
/// - 宽窗口 + 侧边栏（默认）：顶栏最左是侧边栏开关，260dp 侧边栏放标签页列表 +
///   书签 / 历史 / 下载；桌面挤开网页，手机横屏盖在网页上；
/// - 宽窗口 + 顶部标签栏：地址栏上方一排 36dp 标签；矮窗口（手机横屏）往下滚两排
///   一起收起。
/// 工具栏默认平铺、放不下才按优先级收进「⋯」（[FushiTopBarOverflowFit]）。
///
/// 返回（系统返回 / 侧滑 / Esc）：查词弹窗 → 全屏 / 查找条 / 网格 / 抽屉 → 网页
/// 历史 → 关掉由别的标签页打开的子页 → 离开浏览页（[webBrowserBackStep]）。
/// 网页右侧功能侧栏（字幕列表）的缺省 / 最小宽度。
const double kWebBrowserSidePanelDefaultWidth = 360;
const double kWebBrowserSidePanelMinWidth = 280;

class FushiWebBrowserPage extends ConsumerStatefulWidget {
  const FushiWebBrowserPage({required this.initialUrl, super.key});

  /// 打开即加载的地址（地址栏的输入规则，见 [parseWebBrowserAddress]）；空串 =
  /// 只恢复上次的标签页（没有就开一个新标签页）。
  final String initialUrl;

  /// 测试注入：壳的 widget 测试用它代替整个 [WebBrowserTabView]（标签页 WebView 的
  /// 生命周期由 tab_view 自己的测试覆盖，壳测试只看摆放）。
  @visibleForTesting
  static Widget Function(BuildContext context, WebBrowserTab tab)?
  debugTabViewBuilder;

  @override
  ConsumerState<FushiWebBrowserPage> createState() =>
      FushiWebBrowserPageState();
}

/// 浏览页壳的状态（测试经它读标签列表、直接执行快捷键动作）。
class FushiWebBrowserPageState extends ConsumerState<FushiWebBrowserPage>
    with
        WidgetsBindingObserver,
        RouteAware,
        StateResourceScope<FushiWebBrowserPage>
    implements WebBrowserTabHost {
  late final WebBrowserStore _store = ref.read(webBrowserStoreProvider);
  late final List<WebBrowserFeature> _features;
  late final WebBrowserTabsController _tabs;
  late final WebBrowserSuggestionsController _suggestions;
  final FocusNode _addressFocus = FocusNode(debugLabel: 'web-browser-address');

  /// 查找条按标签页各一份 state（切标签不串查找词），壳经它调 step / focusQuery。
  static GlobalObjectKey<WebBrowserFindBarState> _findBarKey(
    WebBrowserTab tab,
  ) => GlobalObjectKey<WebBrowserFindBarState>(tab);

  final GlobalKey<WebBrowserAddressBarState> _addressBar =
      GlobalKey<WebBrowserAddressBarState>();
  final FushiTopBarOverflowFit _toolbarFit = FushiTopBarOverflowFit();

  /// 页内取词：与复习卡面同一套控制器，整页一份；标签页 WebView 经
  /// [SrsCardLookupScope] 登记成取词表面。
  late final SrsCardLookupController _lookup = SrsCardLookupController(
    settings: () {
      final SrsCardLookupSettings reader = srsCardLookupSettingsFromReader();
      return (
        tap: _lookupEnabled,
        hoverAuto: _lookupEnabled && reader.hoverAuto,
      );
    },
  );
  bool _lookupEnabled = true;

  late WebBrowserTabStyle _tabStyle;
  late bool _sidebarOpen;

  /// 侧边栏是抽屉形态时（手机横屏）的开合，与桌面推挤形态的记忆开关分开。
  bool _drawerOpen = false;

  /// 字幕侧栏拖宽进行中的宽度（null = 不在拖，用已存宽度）。
  double? _sidePanelWidthDrag;
  bool _gridOpen = false;
  WebBrowserCollapseState _collapse = const WebBrowserCollapseState();
  final Map<String, Uint8List> _thumbnails = <String, Uint8List>{};

  WebBrowserTab? _watched;

  /// 已向 `appModel.routeObserver` 订阅的本页路由（换路由时重订）。
  PageRoute<Object?>? _observedRoute;

  /// 订阅所用的观察者（dispose 时退订；那时不再经 ref 读 AppModel）。
  late final RouteObserver<PageRoute<Object?>> _routeObserver =
      _appModel.routeObserver;

  /// 前台页是否已收藏：只有地址栏里的星标用它，异步查回来时只重建地址栏。
  final ValueNotifier<bool> _bookmarked = ValueNotifier<bool>(false);
  Uri? _bookmarkCheckedFor;

  /// 查词弹窗开着（外壳只关心开合：滚动收起判据、返回键）。查词控制器每次弹窗内容
  /// 变化都会通知，外壳只在开合翻转时重建，弹窗本身由 [SrsCardLookupHost] 自己订阅。
  bool _lookupOpen = false;
  bool _systemUiHidden = false;

  /// 网页全屏期间设的方向集（null = 没动过，见 [_applyFullscreenDisplay]）。
  List<DeviceOrientation>? _fullscreenOrientations;

  /// 前台标签页处在「竖拿横视频」全屏分屏（[webBrowserFullscreenSplit]）。
  bool _fullscreenSplit = false;

  /// 本页所在的视图（[didChangeDependencies] 里取；转屏回调 [didChangeMetrics] 读它的
  /// 尺寸，回调里不能再拿 context 查祖先）。
  FlutterView? _view;

  AppModel get _appModel => ref.read(appProvider);

  @override
  WebBrowserStore get store => _store;

  @override
  List<WebBrowserFeature> get features => _features;

  @visibleForTesting
  WebBrowserTabsController get tabsController => _tabs;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    onTeardown(() => WidgetsBinding.instance.removeObserver(this));
    final PrefStore prefs = _appModel.prefsRepo;
    _tabStyle = webBrowserTabStyle(prefs);
    _sidebarOpen = webBrowserSidebarOpen(prefs);
    _features = <WebBrowserFeature>[
      ...buildWebBrowserFeatures(
        ref,
        statCalendar: activeStatCalendarReader(
          ProviderScope.containerOf(context, listen: false),
        ),
        lookup: _lookup,
        openExtensionSettings: _openExtensionSettings,
        closeTab: closeTab,
      ),
      _ShortcutKeyBridge(
        registry: _appModel.shortcutRegistry,
        onToken: _onBridgeToken,
      ),
    ];
    for (final WebBrowserFeature f in _features) {
      final Listenable? actionsChanged = f.actionsChanged;
      if (actionsChanged != null) listenTo(actionsChanged, _rebuild);
    }
    _tabs = WebBrowserTabsController(store: _store, features: _features)
      ..persistSession = webBrowserRestoreTabs(prefs);
    // 带进来的地址先开（监听挂上之前：initState 里不能 setState），恢复的会话
    // 随后异步插到它前面。
    final Uri? initial = parseWebBrowserAddress(widget.initialUrl);
    if (initial != null) openTab(initial);
    _tabs.addListener(_onTabsChanged);
    _bindActiveTab();
    listenTo(_store, _onStoreChanged);
    _suggestions = WebBrowserSuggestionsController(
      store: _store,
      provider: () => readWebBrowserSearchProvider(_appModel.prefsRepo),
      onlineEnabled: () => !(_tabs.activeTab?.incognito ?? false),
    );
    _addressFocus.addListener(_rebuild);
    _lookup.addListener(_onLookupChanged);
    unawaited(_restore());
  }

  /// 扩展「扩展设置」（播放器菜单、报错 toast）：统一「浏览器设置」，落在扩展的字幕组。
  void _openExtensionSettings() {
    if (!mounted) return;
    unawaited(_openSettings(group: WebBrowserSettingsGroup.subtitle));
  }

  Future<void> _restore() async {
    try {
      await _tabs.restoreSession();
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('FushiWebBrowserPage.restore', error, stack);
    }
    if (!mounted) return;
    if (_tabs.isEmpty) openTab(null);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _view = View.maybeOf(context);
    final ModalRoute<Object?>? route = ModalRoute.of(context);
    _studyCoverWatch.attach(route);
    _playbackCoverWatch.attach(route);
    if (route is PageRoute<Object?> && !identical(route, _observedRoute)) {
      _routeObserver
        ..unsubscribe(this)
        ..subscribe(this, route);
      _observedRoute = route;
    }
  }

  /// 学习计时的「被盖住」（任何未豁免的模态路由，BUG-3994）：转告各功能。
  late final StudyCoverWatch _studyCoverWatch = StudyCoverWatch(
    onChanged: () {
      if (!mounted) return;
      for (final WebBrowserFeature f in _features) {
        f.onStudyCoverChanged(covered: _studyCoverWatch.covered);
      }
    },
  );

  /// 浏览页被播放页（视频页 / 播放页）盖住 / 露出：转告各功能（页面可见性据此让下面的
  /// 网页别跟着播，BUG-4084）。回调可能在 build 期间同步触发，只转告、不 setState。
  late final PlaybackCoverWatch _playbackCoverWatch = PlaybackCoverWatch(
    onChanged: () {
      if (!mounted) return;
      for (final WebBrowserFeature f in _features) {
        f.onPlaybackCoverChanged(covered: _playbackCoverWatch.covered);
      }
    },
  );

  /// 浏览页被整页路由盖住 / 重新露出：转告各功能（手机遥控据此不在被盖住时抢登记）。
  void _setCovered(bool covered) {
    for (final WebBrowserFeature f in _features) {
      f.onPageCoveredChanged(covered: covered);
    }
  }

  @override
  void didPushNext() => _setCovered(true);

  @override
  void didPopNext() => _setCovered(false);

  @override
  void dispose() {
    if (_observedRoute != null) _routeObserver.unsubscribe(this);
    _studyCoverWatch.dispose();
    _playbackCoverWatch.dispose();
    if (_systemUiHidden) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    if (_fullscreenOrientations != null) {
      unawaited(
        SystemChrome.setPreferredOrientations(kWebBrowserIdleOrientations),
      );
    }
    _tabs.removeListener(_onTabsChanged);
    // 功能的 actionsChanged 监听要先于 f.dispose 撤销（对已 dispose 的 notifier 摘监听会断言）。
    releaseResources();
    for (final WebBrowserFeature f in _features) {
      f.dispose();
    }
    _tabs.dispose();
    _suggestions.dispose();
    _lookup
      ..removeListener(_onLookupChanged)
      ..dispose();
    _bookmarked.dispose();
    _addressFocus.dispose();
    super.dispose();
  }

  @override
  void didChangeMetrics() => _syncFullscreenSplit();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      unawaited(_tabs.flushSession());
    }
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  void _onLookupChanged() {
    final bool open = _lookup.isOpen;
    if (open == _lookupOpen) return;
    _lookupOpen = open;
    _rebuild();
  }

  /// 前台标签页换了：改挂监听、重置滚动收起、按新页同步系统栏与书签星标。
  void _bindActiveTab() {
    final WebBrowserTab? active = _tabs.activeTab;
    if (identical(active, _watched)) return;
    _watched = active;
    if (active != null) {
      listenTo(active, _onActiveTabChanged, slot: #activeTab);
    } else {
      onTeardown(() {}, slot: #activeTab);
    }
    _collapse = const WebBrowserCollapseState();
    _applyFullscreenDisplay(active);
    _refreshBookmark();
  }

  void _onTabsChanged() {
    _bindActiveTab();
    _rebuild();
  }

  void _onActiveTabChanged() {
    final WebBrowserTab? tab = _watched;
    if (tab == null) return;
    _applyFullscreenDisplay(tab);
    if (tab.url != _bookmarkCheckedFor) _refreshBookmark();
    _rebuild();
  }

  void _onStoreChanged() => _refreshBookmark();

  void _refreshBookmark() {
    final Uri? url = _tabs.activeTab?.url;
    _bookmarkCheckedFor = url;
    if (url == null) {
      _bookmarked.value = false;
      return;
    }
    unawaited(
      _store.bookmarkForUrl(url).then((WebBrowserBookmark? b) {
        if (!mounted || _tabs.activeTab?.url != url) return;
        _bookmarked.value = b != null;
      }, onError: (Object _) {}),
    );
  }

  /// 前台页的网页全屏态 → 系统栏、手机方向锁、分屏。方向只在手机上锁：横视频
  /// 转横屏、竖视频转竖屏（[webBrowserFullscreenOrientations]）；退出全屏还原成
  /// [kWebBrowserIdleOrientations]，从没锁过就不碰（别的页可能在管方向）。
  void _applyFullscreenDisplay(WebBrowserTab? tab) {
    final bool fullscreen = tab?.fullscreen ?? false;
    _applySystemUi(fullscreen);
    if (isMobilePlatform) {
      final List<DeviceOrientation> next = webBrowserFullscreenOrientations(
        fullscreen: fullscreen,
        fit: tab?.fullscreenFit ?? WebBrowserFullscreenFit.unknown,
        autoRotate: webBrowserFullscreenAutoRotate(_prefs),
      );
      final List<DeviceOrientation>? applied = _fullscreenOrientations;
      if (fullscreen ? !listEquals(applied, next) : applied != null) {
        _fullscreenOrientations = fullscreen ? next : null;
        unawaited(SystemChrome.setPreferredOrientations(next));
      }
    }
    _syncFullscreenSplit();
  }

  /// 分屏判据随前台页全屏态与视口方向变（转屏走 [didChangeMetrics]）；变了通知功能
  /// 插件（字幕侧栏自动拉开 / 收回）并重排。
  void _syncFullscreenSplit() {
    if (!mounted) return;
    final WebBrowserTab? tab = _tabs.activeTab;
    final Size? size = _view?.physicalSize;
    final bool split =
        tab != null &&
        size != null &&
        webBrowserFullscreenSplit(
          fullscreen: tab.fullscreen,
          fit: tab.fullscreenFit,
          width: size.width,
          height: size.height,
        );
    if (split == _fullscreenSplit) return;
    _fullscreenSplit = split;
    if (tab != null) {
      for (final WebBrowserFeature f in _features) {
        f.onFullscreenSplitChanged(tab, split: split);
      }
    }
    _rebuild();
  }

  void _applySystemUi(bool fullscreen) {
    if (fullscreen == _systemUiHidden) return;
    _systemUiHidden = fullscreen;
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        fullscreen ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      ),
    );
  }

  // ── WebBrowserTabHost ─────────────────────────────────────────────────

  @override
  WebBrowserTab openTab(
    Uri? url, {
    String? openerId,
    int? windowId,
    bool incognito = false,
    bool activate = true,
  }) {
    final WebBrowserTab tab = _tabs.openTab(
      url,
      openerId: openerId,
      windowId: windowId,
      incognito: incognito,
      activate: activate,
    );
    if (webBrowserDesktopModeSupported() &&
        webBrowserDesktopModeDefault(_appModel.prefsRepo)) {
      tab.update(desktopMode: true);
    }
    // 只有用户新建的空白页才把焦点给地址栏。window.open 开出的新窗口（带
    // windowId）在 Android 上发起时也拿不到地址（url 为 null），但它是网页自己
    // 开的页、马上加载内容：不弹地址栏和软键盘。
    if (url == null && windowId == null && activate) {
      WidgetsBinding.instance.addPostFrameCallback((Duration _) {
        if (mounted && identical(_tabs.activeTab, tab)) {
          _addressBar.currentState?.beginEditing();
        }
      });
    }
    return tab;
  }

  @override
  void closeTab(WebBrowserTab tab) {
    _tabs.closeTab(tab);
    _thumbnails.remove(tab.id);
    if (_tabs.isEmpty && !_gridOpen && mounted) Navigator.of(context).pop();
  }

  @override
  bool isActive(WebBrowserTab tab) => _tabs.isActive(tab);

  @override
  void onContentScrolled(WebBrowserTab tab, {required int y, required int dy}) {
    if (!isActive(tab) || !mounted) return;
    final WebBrowserCollapseState next = _collapse.onScroll(y: y, dy: dy);
    if (next.collapsed != _collapse.collapsed) {
      setState(() => _collapse = next);
    } else {
      _collapse = next;
    }
  }

  @override
  void onFullscreenChanged(WebBrowserTab tab, {required bool fullscreen}) {
    tab.update(fullscreen: fullscreen);
  }

  // ── 导航 ─────────────────────────────────────────────────────────────

  PrefStore get _prefs => _appModel.prefsRepo;

  /// 在 [tab]（默认前台页）里打开 [url]；[newTab] 开新标签页。
  void _navigate(Uri url, {WebBrowserTab? tab, bool newTab = false}) {
    final WebBrowserTab? target = newTab ? null : (tab ?? _tabs.activeTab);
    if (target == null) {
      openTab(url);
      return;
    }
    final InAppWebViewController? controller = target.controller;
    if (controller != null) {
      unawaited(
        controller.loadUrl(urlRequest: URLRequest(url: WebUri.uri(url))),
      );
    } else {
      target.update(url: url);
    }
    _tabs.activate(target);
  }

  void _submitAddress(String input) {
    final Uri? url = resolveWebBrowserInput(
      input,
      readWebBrowserSearchProvider(_prefs),
    );
    if (url != null) _navigate(url);
  }

  void _openSuggestion(WebBrowserSuggestion s) {
    final Uri? url =
        s.url ??
        (s.query == null
            ? null
            : readWebBrowserSearchProvider(_prefs).searchUrl(s.query!));
    if (url != null) _navigate(url);
  }

  void _goBack() => unawaited(_tabs.activeTab?.controller?.goBack());

  /// 工具栏「后退」：与系统返回同一条阶梯（[webBrowserBackStep]），退到头就离开
  /// 浏览页——桌面没有系统返回键，这是鼠标离开浏览器的入口。
  void _backOrLeave() => unawaited(Navigator.of(context).maybePop());

  /// 「退出浏览器」：不走后退阶梯（那要先退完网页历史），直接离开浏览页回到
  /// 入口——标签页留在会话里，下次进来照旧。
  void _exitBrowser() {
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  void _goForward() => unawaited(_tabs.activeTab?.controller?.goForward());

  void _reload() {
    final WebBrowserTab? tab = _tabs.activeTab;
    if (tab == null) return;
    tab.setError(null);
    unawaited(tab.controller?.reload());
  }

  Future<void> _toggleBookmark() async {
    final WebBrowserTab? tab = _tabs.activeTab;
    final Uri? url = tab?.url;
    if (tab == null || url == null || tab.incognito) return;
    final WebBrowserBookmark? existing = await _store.bookmarkForUrl(url);
    if (existing != null) {
      await _store.deleteBookmark(existing.id);
    } else {
      await _store.addBookmark(title: tab.displayTitle, url: url);
    }
    _refreshBookmark();
  }

  void _toggleLookup() {
    setState(() => _lookupEnabled = !_lookupEnabled);
    if (!_lookupEnabled) _lookup.closeAll();
  }

  void _setTextZoom(int value) => _tabs.activeTab?.update(textZoom: value);

  void _openFind() {
    final WebBrowserTab? tab = _tabs.activeTab;
    if (tab == null) return;
    if (tab.findOpen) {
      _findBarKey(tab).currentState?.focusQuery();
    } else {
      tab.update(findOpen: true);
    }
  }

  /// F3 / Ctrl+G：查找条开着就跳结果，没开就先打开（与桌面浏览器一致）。
  void _findStep({required bool forward}) {
    final WebBrowserTab? tab = _tabs.activeTab;
    if (tab == null) return;
    if (!tab.findOpen) {
      tab.update(findOpen: true);
      return;
    }
    _findBarKey(tab).currentState?.step(forward: forward);
  }

  /// Ctrl+1…8 跳到第 [index] 个（0 起）标签页，越界不动；[index] 为 -1 = 最后一个。
  void _selectTabAt(int index) {
    final List<WebBrowserTab> tabs = _tabs.tabs;
    if (tabs.isEmpty) return;
    final int i = index < 0 ? tabs.length - 1 : index;
    if (i >= tabs.length) return;
    setState(() => _gridOpen = false);
    _tabs.activate(tabs[i]);
  }

  void _newTab({bool incognito = false}) {
    setState(() => _gridOpen = false);
    openTab(null, incognito: incognito);
  }

  Future<void> _reopenClosedTab() async {
    await _tabs.reopenClosedTab();
  }

  Future<void> _addCurrentSite() async {
    final WebBrowserTab? tab = _tabs.activeTab;
    final Uri? url = tab?.url;
    if (tab == null || url == null) return;
    final List<WebBrowserSite> sites = addWebBrowserSite(
      _loadWebBrowserSites(_appModel),
      WebBrowserSite(
        name: tab.displayTitle,
        url: url,
        openInPlayer: webBrowserSiteDefaultsToPlayer(
          url,
          playerAvailable: webVideoSitesAvailable(),
        ),
      ),
    );
    await _appModel.prefsRepo.setWebBrowserSitesJson(
      encodeWebBrowserSites(sites),
    );
    FushiToast.show(
      msg: t.web_browser_site_added,
      severity: ToastSeverity.success,
    );
  }

  Future<void> _setTabStyle(WebBrowserTabStyle style) async {
    setState(() => _tabStyle = style);
    await setWebBrowserTabStyle(_prefs, style);
  }

  void _toggleSidebar(bool overlay) {
    if (overlay) {
      setState(() => _drawerOpen = !_drawerOpen);
      return;
    }
    setState(() => _sidebarOpen = !_sidebarOpen);
    unawaited(setWebBrowserSidebarOpen(_prefs, _sidebarOpen));
  }

  Future<void> _openGrid() async {
    final WebBrowserTab? tab = _tabs.activeTab;
    final InAppWebViewController? controller = tab?.controller;
    if (tab != null && controller != null && !tab.incognito) {
      try {
        final Uint8List? shot = await controller.takeScreenshot(
          screenshotConfiguration: ScreenshotConfiguration(
            compressFormat: CompressFormat.JPEG,
            quality: 60,
          ),
        );
        if (shot != null) _thumbnails[tab.id] = shot;
      } on Object {
        // 平台不支持截图：网格用色块。
      }
    }
    if (mounted) setState(() => _gridOpen = true);
  }

  void _openDataPage(WebBrowserDataPage page) {
    setState(() => _drawerOpen = false);
    unawaited(
      openWebBrowserDataPage(
        context,
        page,
        store: _store,
        prefs: _prefs,
        feedsAccount: ref.read(webFeedsAccountProvider),
        onOpen: (Uri url, {bool newTab = false}) =>
            _navigate(url, newTab: newTab),
      ),
    );
  }

  /// 「⋯ › 浏览器设置」与播放器菜单「扩展设置」共用的统一入口。
  Future<void> _openSettings({WebBrowserSettingsGroup? group}) async {
    await openWebBrowserSettings(context, group: group);
    if (!mounted) return;
    setState(() {
      _tabStyle = webBrowserTabStyle(_prefs);
      _tabs.persistSession = webBrowserRestoreTabs(_prefs);
    });
  }

  // ── 返回 ─────────────────────────────────────────────────────────────

  bool get _overlayOpen {
    final WebBrowserTab? tab = _tabs.activeTab;
    return _gridOpen ||
        _drawerOpen ||
        (tab?.fullscreen ?? false) ||
        (tab?.findOpen ?? false);
  }

  bool get _openedByOtherTab {
    final String? opener = _tabs.activeTab?.openerId;
    return opener != null && _tabs.tabById(opener) != null;
  }

  WebBrowserBackStep get _backStep => webBrowserBackStep(
    lookupOpen: _lookupOpen,
    canGoBack: _tabs.activeTab?.canGoBack ?? false,
    overlayOpen: _overlayOpen,
    openedByOtherTab: _openedByOtherTab,
  );

  void _onBackBlocked() {
    final WebBrowserTab? tab = _tabs.activeTab;
    switch (_backStep) {
      case WebBrowserBackStep.closeLookup:
        // 搜索期占位没有可见层时 closeTop 返回 false：整栈关掉，别让返回键落空。
        if (!_lookup.closeTop()) _lookup.closeAll();
      case WebBrowserBackStep.dismissOverlay:
        if (tab != null && tab.fullscreen) {
          unawaited(exitTabFullscreen(tab));
          tab.update(fullscreen: false);
        } else if (tab != null && tab.findOpen) {
          tab.update(findOpen: false);
        } else {
          setState(() {
            _gridOpen = false;
            _drawerOpen = false;
          });
        }
      case WebBrowserBackStep.webHistoryBack:
        _goBack();
      case WebBrowserBackStep.closeTab:
        if (tab != null) closeTab(tab);
      case WebBrowserBackStep.leavePage:
        break;
    }
  }

  // ── 快捷键 ───────────────────────────────────────────────────────────

  Set<ModifierKey> _pressedModifiers() {
    final HardwareKeyboard hw = HardwareKeyboard.instance;
    return <ModifierKey>{
      if (hw.isControlPressed) ModifierKey.ctrl,
      if (hw.isShiftPressed) ModifierKey.shift,
      if (hw.isAltPressed) ModifierKey.alt,
      if (hw.isMetaPressed) ModifierKey.meta,
    };
  }

  KeyEventResult _onKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    // 查词弹窗可见时覆盖层（排在页面层之后）参与，命中即已在弹窗上执行（BUG-5968）。
    final SurfaceShortcutHit? hit = resolveSurfaceShortcut(
      _appModel.shortcutRegistry,
      ShortcutSurface.webBrowser,
      KeyboardShortcutInput(
        event.logicalKey,
        modifiers: _pressedModifiers(),
        physicalKey: focusedEditableText() == null ? event.physicalKey : null,
      ),
      isRepeat: event is KeyRepeatEvent,
    );
    if (hit == null) return KeyEventResult.ignored;
    if (hit.ranOnPopup) return KeyEventResult.handled;
    final ShortcutAction action = hit.action;
    return runShortcut(action)
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  /// 手柄按钮（桌面轮询的 [GamepadButtonIntent]，Android 的 gameButton* 键事件经全局
  /// wrapper 汇合到同一 Intent）→ 注册表 `webBrowser` scope（反馈 wegu0vewts）。
  /// 返回 false 交回祖先 / GamepadService 的兜底（焦点导航、A 确认、B 返回上一级）。
  ///
  /// 解析经 [resolveSurfaceGamepadButton] 按分派计划（[ShortcutSurface.webBrowser]）走，
  /// 查词弹窗覆盖层的位置由计划决定，命中弹窗动作已在弹窗上执行完。页面层命中的
  /// 浏览器动作在查词弹窗开着时不执行（执行体让路，与 SRS 复习页同义：换标签、后退…
  /// 不该在弹窗盖着网页时从底下触发），返回 false 交给下一层——弹窗的手柄兜底。
  @visibleForTesting
  bool handleGamepadButton(GamepadButton button) {
    final ({ShortcutAction action, bool ranOnPopup})? hit =
        resolveSurfaceGamepadButton(
          _appModel.shortcutRegistry,
          ShortcutSurface.webBrowser,
          button,
        );
    if (hit == null) return false;
    if (hit.ranOnPopup) return true;
    if (_lookup.isOpen) return false;
    return runShortcut(hit.action);
  }

  /// WebView 持焦时键盘桥回传的 token → 注册表解析（与 Flutter 持焦同一条路）。
  void _onBridgeToken(WebBrowserTab tab, String token) {
    if (!mounted || !isActive(tab)) return;
    final InputBinding? binding = InputBinding.fromBridgeToken(token);
    if (binding == null) return;
    final SurfaceShortcutHit? hit = resolveSurfaceShortcut(
      _appModel.shortcutRegistry,
      ShortcutSurface.webBrowser,
      KeyboardShortcutInput.binding(binding),
    );
    if (hit != null && !hit.ranOnPopup) runShortcut(hit.action);
  }

  /// 执行一个浏览器快捷键动作；返回是否消费。
  @visibleForTesting
  bool runShortcut(ShortcutAction action) {
    final WebBrowserTab? tab = _tabs.activeTab;
    switch (action) {
      case ShortcutAction.webBrowserNewTab:
        _newTab();
      case ShortcutAction.webBrowserCloseTab:
        if (tab != null) closeTab(tab);
      case ShortcutAction.webBrowserReopenClosedTab:
        unawaited(_reopenClosedTab());
      case ShortcutAction.webBrowserFocusAddress:
        _addressBar.currentState?.beginEditing();
      case ShortcutAction.webBrowserNextTab:
        _tabs.activateRelative(1);
      case ShortcutAction.webBrowserPreviousTab:
        _tabs.activateRelative(-1);
      case ShortcutAction.webBrowserFindInPage:
        _openFind();
      case ShortcutAction.webBrowserFindNext:
        _findStep(forward: true);
      case ShortcutAction.webBrowserFindPrevious:
        _findStep(forward: false);
      case ShortcutAction.webBrowserSelectTab1:
        _selectTabAt(0);
      case ShortcutAction.webBrowserSelectTab2:
        _selectTabAt(1);
      case ShortcutAction.webBrowserSelectTab3:
        _selectTabAt(2);
      case ShortcutAction.webBrowserSelectTab4:
        _selectTabAt(3);
      case ShortcutAction.webBrowserSelectTab5:
        _selectTabAt(4);
      case ShortcutAction.webBrowserSelectTab6:
        _selectTabAt(5);
      case ShortcutAction.webBrowserSelectTab7:
        _selectTabAt(6);
      case ShortcutAction.webBrowserSelectTab8:
        _selectTabAt(7);
      case ShortcutAction.webBrowserSelectLastTab:
        _selectTabAt(-1);
      case ShortcutAction.webBrowserNewIncognitoTab:
        // 与菜单 / 标签网格入口同一道门：不支持无痕（Android 系统 WebView 无 MULTI_PROFILE）
        // 时不开一个打着无痕标记、实际没有隔离的标签页，也不吞掉这次按键。
        if (!webBrowserIncognitoSupported()) return false;
        _newTab(incognito: true);
      case ShortcutAction.webBrowserHistoryOpen:
        _openDataPage(WebBrowserDataPage.history);
      case ShortcutAction.webBrowserBookmarksOpen:
        _openDataPage(WebBrowserDataPage.bookmarks);
      case ShortcutAction.webBrowserDownloadsOpen:
        _openDataPage(WebBrowserDataPage.downloads);
      case ShortcutAction.webBrowserBack:
        _goBack();
      case ShortcutAction.webBrowserForward:
        _goForward();
      case ShortcutAction.webBrowserReload:
        _reload();
      case ShortcutAction.webBrowserToggleBookmark:
        unawaited(_toggleBookmark());
      case ShortcutAction.webBrowserZoomIn:
        if (tab != null) _setTextZoom(webBrowserStepTextZoom(tab.textZoom, 1));
      case ShortcutAction.webBrowserZoomOut:
        if (tab != null) _setTextZoom(webBrowserStepTextZoom(tab.textZoom, -1));
      case ShortcutAction.webBrowserZoomReset:
        _setTextZoom(100);
      default:
        return false;
    }
    return true;
  }

  // ── 工具栏 / 菜单 ─────────────────────────────────────────────────────

  List<WebBrowserAction> _featureActions(WebBrowserTab? tab) {
    if (tab == null) return const <WebBrowserAction>[];
    final List<WebBrowserAction> all = <WebBrowserAction>[
      for (final WebBrowserFeature f in _features) ...f.actions(context, tab),
    ];
    all.sort(
      (WebBrowserAction a, WebBrowserAction b) =>
          b.priority.compareTo(a.priority),
    );
    return all;
  }

  FushiToolbarItem _toToolbarItem(WebBrowserAction a) => FushiToolbarItem(
    key: ValueKey<String>('web-browser-action-${a.id}'),
    icon: a.icon,
    label: a.label,
    selected: a.selected,
    onPressed: a.onPressed,
  );

  /// 工具栏动作（高 → 低优先级）。宽度不够时从末尾起收进「⋯」。
  List<FushiToolbarItem> _toolbarItems(WebBrowserShellLayout layout) {
    final WebBrowserTab? tab = _tabs.activeTab;
    final List<WebBrowserAction> feature = _featureActions(tab)
        .where(
          (WebBrowserAction a) =>
              a.placement == WebBrowserActionPlacement.toolbar,
        )
        .toList();
    final List<({int priority, FushiToolbarItem item})> ranked =
        <({int priority, FushiToolbarItem item})>[
          (
            priority: 85,
            item: FushiToolbarItem(
              key: const ValueKey<String>('web-browser-lookup'),
              icon: FushiIcons.readerMode,
              label: _lookupEnabled
                  ? t.web_browser_lookup_on
                  : t.web_browser_lookup_off,
              selected: _lookupEnabled,
              onPressed: _toggleLookup,
            ),
          ),
          for (final WebBrowserAction a in feature)
            (priority: a.priority, item: _toToolbarItem(a)),
          if (layout != WebBrowserShellLayout.bottomBar)
            (
              priority: 40,
              item: FushiToolbarItem(
                key: const ValueKey<String>('web-browser-downloads'),
                icon: FushiIcons.download,
                label: t.web_browser_menu_downloads,
                onPressed: () => _openDataPage(WebBrowserDataPage.downloads),
              ),
            ),
          if (layout == WebBrowserShellLayout.topStrip) ...<
            ({int priority, FushiToolbarItem item})
          >[
            (
              priority: 30,
              item: FushiToolbarItem(
                key: const ValueKey<String>('web-browser-bookmarks'),
                icon: FushiIcons.bookmarks,
                label: t.web_browser_menu_bookmarks,
                onPressed: () => _openDataPage(WebBrowserDataPage.bookmarks),
              ),
            ),
            (
              priority: 29,
              item: FushiToolbarItem(
                key: const ValueKey<String>('web-browser-history'),
                icon: FushiIcons.history,
                label: t.web_browser_menu_history,
                onPressed: () => _openDataPage(WebBrowserDataPage.history),
              ),
            ),
          ],
        ];
    ranked.sort(
      (
        ({int priority, FushiToolbarItem item}) a,
        ({int priority, FushiToolbarItem item}) b,
      ) => b.priority.compareTo(a.priority),
    );
    return <FushiToolbarItem>[for (final r in ranked) r.item];
  }

  List<WebBrowserMenuSection> _menuSections({
    required WebBrowserShellLayout layout,
    required List<FushiToolbarItem> overflow,
  }) {
    final WebBrowserTab? tab = _tabs.activeTab;
    final bool hasPage = tab?.url != null;
    final List<WebBrowserAction> featureMenu = _featureActions(tab)
        .where(
          (WebBrowserAction a) => a.placement == WebBrowserActionPlacement.menu,
        )
        .toList();
    return <WebBrowserMenuSection>[
      WebBrowserMenuItems(<WebBrowserMenuItem>[
        for (final FushiToolbarItem item in overflow)
          WebBrowserMenuItem(
            id: 'overflow-${item.key}',
            icon: item.icon,
            label: item.label,
            selected: item.selected,
            enabled: item.onPressed != null,
            onSelected: item.onPressed ?? () {},
          ),
      ]),
      WebBrowserMenuItems(<WebBrowserMenuItem>[
        WebBrowserMenuItem(
          id: 'new-tab',
          icon: FushiIcons.add,
          label: t.web_browser_tab_new,
          onSelected: _newTab,
        ),
        if (webBrowserIncognitoSupported())
          WebBrowserMenuItem(
            id: 'new-incognito-tab',
            icon: FushiIcons.incognito,
            label: t.web_browser_tab_new_incognito,
            onSelected: () => _newTab(incognito: true),
          ),
      ]),
      WebBrowserMenuItems(<WebBrowserMenuItem>[
        WebBrowserMenuItem(
          id: 'history',
          icon: FushiIcons.history,
          label: t.web_browser_menu_history,
          onSelected: () => _openDataPage(WebBrowserDataPage.history),
        ),
        WebBrowserMenuItem(
          id: 'feeds',
          icon: FushiIcons.subscriptions,
          label: t.web_browser_feeds,
          onSelected: () => _openDataPage(WebBrowserDataPage.feeds),
        ),
        WebBrowserMenuItem(
          id: 'bookmarks',
          icon: FushiIcons.bookmarks,
          label: t.web_browser_menu_bookmarks,
          onSelected: () => _openDataPage(WebBrowserDataPage.bookmarks),
        ),
        WebBrowserMenuItem(
          id: 'downloads',
          icon: FushiIcons.download,
          label: t.web_browser_menu_downloads,
          onSelected: () => _openDataPage(WebBrowserDataPage.downloads),
        ),
      ]),
      WebBrowserMenuItems(<WebBrowserMenuItem>[
        WebBrowserMenuItem(
          id: 'forward',
          icon: FushiIcons.forward,
          label: t.web_browser_forward,
          enabled: tab?.canGoForward ?? false,
          onSelected: _goForward,
        ),
        WebBrowserMenuItem(
          id: 'find',
          icon: FushiIcons.findInPage,
          label: t.web_browser_find_hint,
          enabled: hasPage,
          onSelected: _openFind,
        ),
        WebBrowserMenuItem(
          id: 'share',
          icon: FushiIcons.share,
          label: t.share,
          enabled: hasPage,
          onSelected: () => unawaited(shareTabUrl(tab!)),
        ),
        WebBrowserMenuItem(
          id: 'copy-link',
          icon: FushiIcons.copy,
          label: t.web_browser_link_copy,
          enabled: hasPage,
          onSelected: () => unawaited(copyTabUrl(tab!)),
        ),
        WebBrowserMenuItem(
          id: 'open-external',
          icon: FushiIcons.openInNew,
          label: t.web_browser_menu_open_external,
          enabled: hasPage,
          onSelected: () => unawaited(openTabInSystemBrowser(tab!)),
        ),
        WebBrowserMenuItem(
          id: 'site-add',
          icon: FushiIcons.bookmarkAdd,
          label: t.web_browser_site_add,
          enabled: hasPage,
          onSelected: () => unawaited(_addCurrentSite()),
        ),
        if (webBrowserDesktopModeSupported())
          WebBrowserMenuItem(
            id: 'desktop-site',
            icon: FushiIcons.laptop,
            label: t.web_browser_menu_desktop_site,
            selected: tab?.desktopMode ?? false,
            enabled: tab != null,
            onSelected: () => tab?.update(desktopMode: !(tab.desktopMode)),
          ),
      ]),
      if (tab != null)
        WebBrowserMenuWidget(
          id: 'text-size',
          height: 56,
          builder: (BuildContext _) => WebBrowserTextZoomRow(
            value: tab.textZoom,
            onChanged: _setTextZoom,
          ),
        ),
      if (layout != WebBrowserShellLayout.bottomBar)
        WebBrowserMenuWidget(
          id: 'tab-style',
          height: 84,
          builder: (BuildContext _) => WebBrowserTabStyleSegments(
            value: _tabStyle,
            onChanged: (WebBrowserTabStyle s) => unawaited(_setTabStyle(s)),
          ),
        ),
      WebBrowserMenuItems(<WebBrowserMenuItem>[
        for (final WebBrowserAction a in featureMenu)
          WebBrowserMenuItem(
            id: 'feature-${a.id}',
            icon: a.icon,
            label: a.label,
            selected: a.selected,
            enabled: a.onPressed != null,
            onSelected: a.onPressed ?? () {},
          ),
      ]),
      WebBrowserMenuItems(<WebBrowserMenuItem>[
        WebBrowserMenuItem(
          id: 'settings',
          icon: FushiIcons.settings,
          label: t.web_browser_menu_settings,
          onSelected: () => unawaited(_openSettings()),
        ),
        WebBrowserMenuItem(
          id: 'exit',
          icon: FushiIcons.exitToApp,
          label: t.web_browser_exit,
          onSelected: _exitBrowser,
        ),
      ]),
    ];
  }

  /// 测试钩子：标签区域的右键菜单只认鼠标次键（[ContextMenuTrigger]），集成测试
  /// 禁止坐标点击，经它在标签 [globalPosition] 处弹同一份菜单。
  @visibleForTesting
  void debugShowTabContextMenu(WebBrowserTab tab, Offset globalPosition) =>
      _showTabContextMenu(tab, globalPosition);

  /// 标签区域右键 / 长按菜单。
  void _showTabContextMenu(WebBrowserTab tab, Offset position) {
    final bool wide =
        webBrowserChromeLayout(size: MediaQuery.sizeOf(context)) ==
        WebBrowserChromeLayout.top;
    unawaited(
      showWebBrowserMenu(
        context: context,
        globalPosition: position,
        sections: <WebBrowserMenuSection>[
          if (wide)
            WebBrowserMenuItems(<WebBrowserMenuItem>[
              if (_tabStyle == WebBrowserTabStyle.sidebar)
                WebBrowserMenuItem(
                  id: 'use-top',
                  icon: FushiIcons.tab,
                  label: t.web_browser_tab_style_use_top,
                  onSelected: () =>
                      unawaited(_setTabStyle(WebBrowserTabStyle.topStrip)),
                )
              else
                WebBrowserMenuItem(
                  id: 'use-sidebar',
                  icon: FushiIcons.sidebar,
                  label: t.web_browser_tab_style_use_sidebar,
                  onSelected: () =>
                      unawaited(_setTabStyle(WebBrowserTabStyle.sidebar)),
                ),
            ]),
          WebBrowserMenuItems(<WebBrowserMenuItem>[
            WebBrowserMenuItem(
              id: 'tab-close',
              icon: FushiIcons.close,
              label: t.web_browser_tab_close,
              onSelected: () => closeTab(tab),
            ),
            WebBrowserMenuItem(
              id: 'tab-close-others',
              icon: FushiIcons.deleteSweep,
              label: t.web_browser_tab_close_others,
              enabled: _tabs.length > 1,
              onSelected: () => _tabs.closeOtherTabs(tab),
            ),
            WebBrowserMenuItem(
              id: 'tab-reopen',
              icon: FushiIcons.undo,
              label: t.web_browser_tab_reopen_closed,
              onSelected: () => unawaited(_reopenClosedTab()),
            ),
          ]),
          WebBrowserMenuItems(<WebBrowserMenuItem>[
            WebBrowserMenuItem(
              id: 'tab-copy-link',
              icon: FushiIcons.copy,
              label: t.web_browser_link_copy,
              enabled: tab.url != null,
              onSelected: () => unawaited(copyTabUrl(tab)),
            ),
          ]),
        ],
      ),
    );
  }

  WebBrowserTabCallbacks get _tabCallbacks => WebBrowserTabCallbacks(
    isActive: isActive,
    onSelect: (WebBrowserTab tab) {
      _tabs.activate(tab);
      if (_drawerOpen) setState(() => _drawerOpen = false);
    },
    onClose: closeTab,
    onNewTab: _newTab,
    onNewIncognitoTab: webBrowserIncognitoSupported()
        ? () => _newTab(incognito: true)
        : null,
    onContextMenu: _showTabContextMenu,
    onReorder: _tabs.reorder,
  );

  // ── 构建：chrome ─────────────────────────────────────────────────────

  /// 横向标签栏底色（与 [WebBrowserTabStrip] 自身一致；进标题行时整行同色）。
  Color _tabStripColor(BuildContext context) =>
      FushiRoleColors.of(context).pageBackground;

  /// 桌面自绘标题栏下，宽屏横向标签栏直接占标题栏那一行（Chrome / Edge 式），
  /// 不再在空着的标题行下面另起一行。网页全屏、工具栏收成迷你条时退回原排法
  /// （标题行仍是整条拖动区）。
  bool _tabStripInCaption(
    BuildContext context,
    WebBrowserShellLayout layout,
    Size size,
  ) {
    if (!FushiDesktopTitleBar.isEnabled) return false;
    if (layout != WebBrowserShellLayout.topStrip) return false;
    if (_tabs.activeTab?.fullscreen ?? false) return false;
    if (_collapseAllowed(layout, size) && _collapse.collapsed) return false;
    return MediaQuery.paddingOf(context).top > 0;
  }

  Color _barColor(BuildContext context) => webBrowserBarColor(context);

  Widget _addressBarFor(
    BuildContext context, {
    required bool reloadInside,
    required WebBrowserSuggestionsDirection direction,
  }) {
    final WebBrowserTab? tab = _tabs.activeTab;
    return ValueListenableBuilder<bool>(
      valueListenable: _bookmarked,
      builder: (BuildContext context, bool bookmarked, Widget? _) =>
          WebBrowserAddressBar(
            key: _addressBar,
            url: tab?.url,
            focusNode: _addressFocus,
            suggestions: _suggestions,
            onSubmitted: _submitAddress,
            onOpenSuggestion: _openSuggestion,
            bookmarked: bookmarked,
            onToggleBookmark: tab?.url != null && !(tab?.incognito ?? true)
                ? () => unawaited(_toggleBookmark())
                : null,
            onReload: reloadInside && tab?.url != null ? _reload : null,
            incognito: tab?.incognito ?? false,
            insecure: tab?.error?.kind == WebBrowserLoadErrorKind.certificate,
            direction: direction,
          ),
    );
  }

  Widget _iconButton({
    required Key key,
    required IconData icon,
    required String tooltip,
    required VoidCallback? onTap,
    bool selected = false,
    bool opensMenu = false,
  }) => FushiIconButton(
    key: key,
    icon: icon,
    tooltip: tooltip,
    selected: selected,
    opensMenu: opensMenu,
    onTap: onTap,
  );

  /// 动作按钮 + 「⋯」：在 [budget] 宽度里能平铺几颗就平铺几颗。
  List<Widget> _actionButtons(
    BuildContext context, {
    required WebBrowserShellLayout layout,
    required double budget,
    Widget? beforeMenu,
    double beforeMenuWidth = 0,
  }) {
    final List<FushiToolbarItem> items = _toolbarItems(layout);
    final int visible = _toolbarFit.visibleFor(
      groups: <List<FushiToolbarItem>>[items],
      budget: budget - beforeMenuWidth,
      pinnedMenu: true,
    );
    final ({
      List<List<FushiToolbarItem>> groups,
      List<FushiToolbarItem> overflow,
    })
    split = fushiTopBarSplitActions(
      <List<FushiToolbarItem>>[items],
      const <FushiToolbarItem>[],
      visible,
    );
    return <Widget>[
      for (final List<FushiToolbarItem> g in split.groups)
        for (final FushiToolbarItem item in g)
          _iconButton(
            key: item.key ?? ValueKey<String>(item.label),
            icon: item.icon,
            tooltip: item.label,
            selected: item.selected,
            onTap: item.onPressed,
          ),
      ?beforeMenu,
      Builder(
        builder: (BuildContext anchor) => _iconButton(
          key: const ValueKey<String>('web-browser-more'),
          icon: FushiIcons.more,
          tooltip: MaterialLocalizations.of(context).showMenuTooltip,
          opensMenu: true,
          onTap: () => unawaited(
            showWebBrowserMenu(
              context: context,
              anchor: anchor,
              sections: _menuSections(layout: layout, overflow: split.overflow),
            ),
          ),
        ),
      ),
    ];
  }

  /// 宽窗口顶栏（48dp）：[侧边栏开关] 后退 刷新 | 地址栏 | 动作 ⋯。
  Widget _buildTopBar(
    BuildContext context,
    WebBrowserShellLayout layout, {
    required bool overlaySidebar,
    required bool compactHeight,
  }) {
    final WebBrowserTab? tab = _tabs.activeTab;
    final bool sidebar = layout == WebBrowserShellLayout.sidebar;
    final bool sidebarShown = overlaySidebar ? _drawerOpen : _sidebarOpen;
    final List<Widget> leading = <Widget>[
      _iconButton(
        key: const ValueKey<String>('web-browser-exit'),
        icon: FushiIcons.exitToApp,
        tooltip: t.web_browser_exit,
        onTap: _exitBrowser,
      ),
      if (sidebar)
        _iconButton(
          key: const ValueKey<String>('web-browser-sidebar-toggle'),
          icon: FushiIcons.sidebar,
          tooltip: t.web_browser_sidebar_toggle,
          selected: sidebarShown,
          onTap: () => _toggleSidebar(overlaySidebar),
        ),
      _iconButton(
        key: const ValueKey<String>('web-browser-back'),
        icon: FushiIcons.back,
        tooltip: t.back,
        onTap: _backOrLeave,
      ),
      if (!compactHeight)
        _iconButton(
          key: const ValueKey<String>('web-browser-reload'),
          icon: FushiIcons.refresh,
          tooltip: t.refresh,
          onTap: tab?.url != null ? _reload : null,
        ),
    ];
    return Container(
      key: const ValueKey<String>('web-browser-toolbar'),
      height: kWebBrowserTopBarHeight,
      color: _barColor(context),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints box) {
          final double slot = fushiTopBarActionSlotWidth(context);
          final double addressMin = compactHeight ? 200 : 280;
          final double budget =
              box.maxWidth - leading.length * slot - addressMin - 16;
          return Row(
            children: <Widget>[
              ...leading,
              const SizedBox(width: 8),
              Expanded(
                child: _addressBarFor(
                  context,
                  reloadInside: compactHeight,
                  direction: WebBrowserSuggestionsDirection.down,
                ),
              ),
              const SizedBox(width: 8),
              ..._actionButtons(context, layout: layout, budget: budget),
            ],
          );
        },
      ),
    );
  }

  Widget _tabCountButton(BuildContext context) {
    final int count = _tabs.length;
    final ThemeData theme = Theme.of(context);
    final Color fg = FushiRoleColors.of(context).label;
    final Widget content = SizedBox.square(
      dimension: 48,
      child: Center(
        child: Container(
          width: 22,
          height: 22,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            border: Border.all(color: fg, width: 1.8),
            borderRadius: FushiBorderRadius.chip,
          ),
          child: Text(
            count > 99 ? '99+' : '$count',
            style: theme.textTheme.labelSmall?.copyWith(
              color: fg,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
    return FushiTooltip(
      message: t.web_browser_tab_count(count: count),
      child: FushiSkinSwitch(
        material: (BuildContext context) => Semantics(
          button: true,
          label: t.web_browser_tab_count(count: count),
          excludeSemantics: true,
          child: FushiPressScale(
            child: InkResponse(
              key: const ValueKey<String>('web-browser-tab-count'),
              radius: 24,
              onTap: () => unawaited(_openGrid()),
              child: content,
            ),
          ),
        ),
        apple: (BuildContext context) => FushiPressScale(
          child: FushiPlainButton(
            key: const ValueKey<String>('web-browser-tab-count'),
            semanticLabel: t.web_browser_tab_count(count: count),
            borderRadius: const BorderRadius.all(Radius.circular(48 / 2)),
            onPressed: () => unawaited(_openGrid()),
            child: ExcludeSemantics(child: content),
          ),
        ),
      ),
    );
  }

  /// 竖屏底栏：后退 | 地址栏（刷新在内）| 查词等动作 | 标签数 | ⋯。
  Widget _buildBottomBar(BuildContext context) {
    return GestureDetector(
      onVerticalDragEnd: (DragEndDetails d) {
        if ((d.primaryVelocity ?? 0) > 200 &&
            webBrowserCollapseOnScroll(_prefs)) {
          setState(
            () => _collapse = const WebBrowserCollapseState(collapsed: true),
          );
        }
      },
      child: Container(
        key: const ValueKey<String>('web-browser-toolbar'),
        color: _barColor(context),
        padding: withBottomSafeInset(
          context,
          const EdgeInsets.fromLTRB(4, 6, 4, 6),
        ),
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints box) {
            final double slot = fushiTopBarActionSlotWidth(context);
            final double budget = box.maxWidth - slot - 180 - 8;
            return Row(
              children: <Widget>[
                _iconButton(
                  key: const ValueKey<String>('web-browser-back'),
                  icon: FushiIcons.back,
                  tooltip: t.back,
                  onTap: _backOrLeave,
                ),
                Expanded(
                  child: _addressBarFor(
                    context,
                    reloadInside: true,
                    direction: WebBrowserSuggestionsDirection.up,
                  ),
                ),
                const SizedBox(width: 4),
                ..._actionButtons(
                  context,
                  layout: WebBrowserShellLayout.bottomBar,
                  budget: budget,
                  beforeMenu: _tabCountButton(context),
                  beforeMenuWidth: slot,
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// 收起后的小地址条（26dp，只剩「🔒 域名」）：点一下或往回划展开。
  Widget _buildMiniBar(BuildContext context) {
    final Uri? url = _tabs.activeTab?.url;
    final ThemeData theme = Theme.of(context);
    void expand() =>
        setState(() => _collapse = const WebBrowserCollapseState());
    return Semantics(
      button: true,
      label: t.web_browser_toolbar_expand,
      child: GestureDetector(
        key: const ValueKey<String>('web-browser-mini-bar'),
        behavior: HitTestBehavior.opaque,
        onTap: expand,
        onVerticalDragEnd: (DragEndDetails _) => expand(),
        child: Container(
          height: kWebBrowserMiniBarHeight,
          color: FushiRoleColors.of(context).pageBackground,
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              FushiIcon(
                url?.scheme == 'https' ? FushiIcons.lock : FushiIcons.info,
                size: 12,
              ),
              const SizedBox(width: 4),
              Text(
                url?.host ?? t.web_browser_tab_new,
                style: theme.textTheme.labelSmall,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 加载进度线：只有它订阅前台页的 [WebBrowserTab.progressListenable]，进度每变一个
  /// 百分点只重建这一条线，外壳不跟着重建。
  Widget _progressLine(BuildContext context) {
    final WebBrowserTab? tab = _tabs.activeTab;
    final bool loading = tab?.loading ?? false;
    Widget line(double value) => FushiLinearProgressIndicator(
      key: const ValueKey<String>('web-browser-progress'),
      value: value,
      minHeight: 2,
      backgroundColor: Colors.transparent,
    );
    return SizedBox(
      height: 2,
      child: AnimatedOpacity(
        opacity: loading ? 1 : 0,
        duration: fushiMotionDuration(context, FushiMotion.short),
        child: tab == null || !loading
            ? line(1)
            : ValueListenableBuilder<double>(
                valueListenable: tab.progressListenable,
                builder: (BuildContext context, double value, Widget? _) =>
                    line(value),
              ),
      ),
    );
  }

  // ── 构建：内容 ───────────────────────────────────────────────────────

  Widget _buildStartView(BuildContext context, WebBrowserTab tab) {
    final List<WebBrowserSite> sites = _loadWebBrowserSites(_appModel);
    return ColoredBox(
      key: ValueKey<String>('web-browser-start-${tab.id}'),
      color: FushiRoleColors.of(context).pageBackground,
      child: FushiEntranceScope(
        child: GridView.builder(
          padding: const EdgeInsets.all(16),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 200,
            mainAxisExtent: 116,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
          ),
          itemCount: sites.length,
          itemBuilder: fushiStaggeredItemBuilder(
            (BuildContext context, int i) => _WebBrowserSiteTile(
              site: sites[i],
              onOpen: () => _navigate(sites[i].url, tab: tab),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTabBody(BuildContext context, WebBrowserTab tab) {
    return ListenableBuilder(
      listenable: tab,
      builder: (BuildContext context, Widget? _) {
        // 没有地址的页画起始页——除了 window.open 开出的新窗口：它带 windowId，
        // Android 发起时 request.url 为 null，地址要等页面加载后由 WebView 回填；
        // 这时必须照常建 WebView 接走 windowId，否则平台侧挂着的新窗口没人认领，
        // 弹窗内容丢失、只剩一张空白起始页。
        if (!tab.needsWebView) {
          return _buildStartView(context, tab);
        }
        final WebBrowserLoadError? error = tab.error;
        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            FushiWebBrowserPage.debugTabViewBuilder?.call(context, tab) ??
                WebBrowserTabView(
                  key: ValueKey<String>(tab.id),
                  tab: tab,
                  host: this,
                  lookupEnabled: _lookupEnabled,
                ),
            if (error != null)
              WebBrowserErrorView(
                error: error,
                onRetry: () => retryTabLoad(tab),
              ),
          ],
        );
      },
    );
  }

  Widget _buildTabs(BuildContext context) {
    final WebBrowserTab? active = _tabs.activeTab;
    final WebBrowserTab? findTab = active != null && active.findOpen
        ? active
        : null;
    final List<Widget> statusBars = <Widget>[
      for (final WebBrowserFeature f in _features)
        if (f.statusBar(context) case final Widget bar)
          KeyedSubtree(
            key: ValueKey<String>('web-browser-status-${f.id}'),
            child: bar,
          ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (findTab != null)
          WebBrowserFindBar(key: _findBarKey(findTab), tab: findTab),
        // 功能的进行中状态（可取消）：出现 / 消失走尺寸动画，时长取 FushiMotion。
        FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.short),
          curve: FushiMotion.standard,
          alignment: Alignment.topCenter,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: statusBars,
          ),
        ),
        Expanded(
          child: _withSidePanel(
            context,
            active,
            Stack(
              fit: StackFit.expand,
              children: <Widget>[
                for (final WebBrowserTab tab in _tabs.tabs)
                  if (_tabs.isLive(tab) || identical(tab, active))
                    Offstage(
                      key: ValueKey<String>('web-browser-tab-${tab.id}'),
                      offstage: !identical(tab, active),
                      child: TickerMode(
                        enabled: identical(tab, active),
                        child: _buildTabBody(context, tab),
                      ),
                    ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// 功能侧栏（[WebBrowserFeature.sidePanel]）：宽（≥ 720dp）排在网页右侧，左边缘
  /// 可拖宽（与视频页字幕列表同一个宽度偏好，0 = 缺省 360dp），窄窗口是盖住网页
  /// 下半部的底部抽屉。网页本体的子树位置恒定（侧栏增删不重挂
  /// WebView，否则平台视图会重载）。全屏看视频时不出侧栏。
  Widget _withSidePanel(
    BuildContext context,
    WebBrowserTab? active,
    Widget pages,
  ) {
    Widget? panel;
    // 全屏看视频时不出侧栏，「竖拿横视频」分屏除外（视频贴顶、下面给字幕列表）。
    final bool split = _fullscreenSplit;
    if (active != null && (!active.fullscreen || split)) {
      for (final WebBrowserFeature f in _features) {
        panel = f.sidePanel(context, active);
        if (panel != null) break;
      }
    }
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        final bool wide = !split && box.maxWidth >= 720;
        // 拖动中逐帧跟手，不走开合动画。
        final Duration d = _sidePanelWidthDrag != null
            ? Duration.zero
            : fushiMotionDuration(context, FushiMotion.medium);
        final double maxPanelWidth = box.maxWidth * 0.6;
        final double storedWidth = _appModel.prefsRepo.videoSubtitleListWidth;
        final double panelWidth = wide
            ? (_sidePanelWidthDrag ??
                      (storedWidth > 0
                          ? storedWidth
                          : kWebBrowserSidePanelDefaultWidth))
                  .clamp(kWebBrowserSidePanelMinWidth, maxPanelWidth)
            : box.maxWidth;
        // 分屏：上面留出视频（16:9 按宽铺满，避开刘海）的高度，其余全给侧栏，
        // 网页被推挤而不是被盖住，伪全屏的视频随之缩进上半区。
        final double splitTop = split ? MediaQuery.paddingOf(context).top : 0;
        final double panelHeight = wide
            ? box.maxHeight
            : split
            ? box.maxHeight -
                  splitTop -
                  webBrowserFullscreenSplitVideoHeight(
                    width: box.maxWidth,
                    height: box.maxHeight,
                  )
            : box.maxHeight * 0.45;
        final bool open = panel != null;
        final bool push = split && open;
        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            AnimatedPadding(
              duration: d,
              curve: FushiMotion.standard,
              padding: EdgeInsetsDirectional.only(
                end: wide && open ? panelWidth : 0,
                top: push ? splitTop : 0,
                bottom: push ? panelHeight : 0,
              ),
              child: pages,
            ),
            AnimatedPositionedDirectional(
              duration: d,
              curve: FushiMotion.standard,
              end: wide ? (open ? 0 : -panelWidth) : 0,
              top: wide
                  ? 0
                  : (open ? box.maxHeight - panelHeight : box.maxHeight),
              width: panelWidth,
              height: panelHeight,
              child: AnimatedSwitcher(
                duration: d,
                switchInCurve: FushiMotion.enter,
                switchOutCurve: FushiMotion.exit,
                child: panel == null
                    ? const SizedBox.shrink()
                    : ClipRRect(
                        key: const ValueKey<String>('web-browser-side-panel'),
                        borderRadius: wide
                            ? BorderRadius.zero
                            : const BorderRadius.vertical(
                                top: Radius.circular(24),
                              ),
                        child: wide
                            ? Stack(
                                fit: StackFit.expand,
                                children: <Widget>[
                                  panel,
                                  PositionedDirectional(
                                    start: 0,
                                    top: 0,
                                    bottom: 0,
                                    child: _sidePanelResizeHandle(
                                      currentWidth: panelWidth,
                                      maxWidth: maxPanelWidth,
                                    ),
                                  ),
                                ],
                              )
                            : panel,
                      ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// 侧栏左边缘的拖宽把手：向左拖变宽，松手落偏好，双击复位缺省宽度。
  Widget _sidePanelResizeHandle({
    required double currentWidth,
    required double maxWidth,
  }) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeLeftRight,
      child: GestureDetector(
        key: const ValueKey<String>('web-browser-side-panel-resize'),
        behavior: HitTestBehavior.translucent,
        onHorizontalDragUpdate: (DragUpdateDetails details) {
          final double base = _sidePanelWidthDrag ?? currentWidth;
          final bool rtl = Directionality.of(context) == TextDirection.rtl;
          final double dx = rtl ? -details.delta.dx : details.delta.dx;
          setState(
            () => _sidePanelWidthDrag = (base - dx).clamp(
              kWebBrowserSidePanelMinWidth,
              maxWidth,
            ),
          );
        },
        onHorizontalDragEnd: (DragEndDetails _) {
          final double? dragged = _sidePanelWidthDrag;
          if (dragged != null) {
            unawaited(_appModel.prefsRepo.setVideoSubtitleListWidth(dragged));
          }
          setState(() => _sidePanelWidthDrag = null);
        },
        onDoubleTap: () {
          unawaited(
            _appModel.prefsRepo
                .setVideoSubtitleListWidth(0)
                .then((_) => mounted ? setState(() {}) : null),
          );
        },
        child: SizedBox(
          width: 8,
          child: Center(
            child: Container(
              width: 2,
              // 2dp 细条两端全圆（胶囊），不另立圆角数值。
              decoration: ShapeDecoration(
                color: cs.outlineVariant,
                shape: const StadiumBorder(),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSidebar(BuildContext context) => WebBrowserSidebar(
    tabs: _tabs.tabs,
    callbacks: _tabCallbacks,
    store: _store,
    onOpenUrl: (Uri url) {
      setState(() => _drawerOpen = false);
      _navigate(url);
    },
    onOpenPage: _openDataPage,
  );

  /// 浏览页的壳：窄（竖屏底栏）与宽（顶栏 / 侧边栏）两种形态共用**同一棵树**，
  /// 只有网页区周边的 chrome 随形态增删、换位。
  ///
  /// 树形必须恒定：手机旋转会在两种形态之间切换，曾经窄 / 宽是两棵结构不同的树
  /// （窄：`Column > Expanded > 标签页`；宽：`Column > Expanded > Row > Expanded >
  /// Stack > 标签页`），标签页的父链一变，[WebBrowserTabView] 的 State 连同里面的
  /// InAppWebView 被销毁重建——网页重载、YouTube 播放中断（iOS 真机报告）。所以网页
  /// 区固定是带 key 的 `Expanded > Row > Expanded > Stack > 标签页`：
  /// - 带 key：列首尾的 chrome（窄是状态栏垫块 + 底栏，宽是标题栏垫块 + 顶栏；网页
  ///   全屏时还同时增删）不论怎么增删，网页区都能在 [Element.updateChildren] 里按
  ///   key 配回原元素，不被卸载重挂；
  /// - 窄形态下 Row 左边的推挤侧边栏宽度恒为 0、不建侧边栏内容，Stack 上层的抽屉
  ///   只在宽侧边栏形态出现，都排在标签页之后，增删不影响标签页的位置。
  Widget _buildShell(
    BuildContext context,
    WebBrowserShellLayout layout,
    Size size,
  ) {
    final bool narrow = layout == WebBrowserShellLayout.bottomBar;
    final bool fullscreen = _tabs.activeTab?.fullscreen ?? false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (narrow)
          ..._narrowTopChrome(context, fullscreen: fullscreen)
        else
          ..._wideTopChrome(context, layout, size, fullscreen: fullscreen),
        Expanded(
          key: const ValueKey<String>('web-browser-content'),
          child: _buildContent(context, layout, size, fullscreen: fullscreen),
        ),
        if (narrow && !fullscreen) ..._narrowBottomChrome(context, size),
      ],
    );
  }

  /// 网页区：左侧推挤侧边栏 + 标签页 + 盖在网页上的侧边栏抽屉。窄 / 宽形态同构，
  /// 见 [_buildShell]。
  Widget _buildContent(
    BuildContext context,
    WebBrowserShellLayout layout,
    Size size, {
    required bool fullscreen,
  }) {
    final bool narrow = layout == WebBrowserShellLayout.bottomBar;
    final bool overlaySidebar = webBrowserSidebarOverlays(size: size);
    final Duration duration = fushiMotionDuration(context, FushiMotion.medium);
    final bool sidebar = layout == WebBrowserShellLayout.sidebar;
    final bool pushOpen = sidebar && !overlaySidebar && _sidebarOpen;
    final bool drawerOpen = sidebar && overlaySidebar && _drawerOpen;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AnimatedContainer(
          duration: duration,
          curve: FushiMotion.standard,
          width: pushOpen && !fullscreen ? kWebBrowserSidebarWidth : 0,
          child: ClipRect(
            child: OverflowBox(
              alignment: Alignment.centerRight,
              minWidth: kWebBrowserSidebarWidth,
              maxWidth: kWebBrowserSidebarWidth,
              child: narrow || overlaySidebar
                  ? const SizedBox.shrink()
                  : _hiddenUnless(
                      pushOpen && !fullscreen,
                      _buildSidebar(context),
                    ),
            ),
          ),
        ),
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              KeyedSubtree(
                key: const ValueKey<String>('web-browser-tabs'),
                child: _buildTabs(context),
              ),
              if (sidebar && overlaySidebar && !fullscreen) ...<Widget>[
                IgnorePointer(
                  ignoring: !drawerOpen,
                  child: AnimatedOpacity(
                    opacity: drawerOpen ? 1 : 0,
                    duration: duration,
                    child: GestureDetector(
                      key: const ValueKey<String>('web-browser-sidebar-scrim'),
                      onTap: () => setState(() => _drawerOpen = false),
                      child: const ColoredBox(color: Color(0x47000000)),
                    ),
                  ),
                ),
                AnimatedPositioned(
                  duration: duration,
                  curve: FushiMotion.standard,
                  left: drawerOpen ? 0 : -kWebBrowserSidebarWidth - 16,
                  top: 0,
                  bottom: 0,
                  width: kWebBrowserSidebarWidth,
                  child: FushiSkinSwitch(
                    material: (BuildContext context) => Material(
                      elevation: drawerOpen ? 4 : 0,
                      child: _buildSidebar(context),
                    ),
                    apple: (BuildContext context) => _buildSidebar(context),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  /// 宽形态网页区上方的 chrome：标题栏让位垫块、顶部标签栏 + 顶栏（或收起后的
  /// 小地址条）、加载进度线。
  List<Widget> _wideTopChrome(
    BuildContext context,
    WebBrowserShellLayout layout,
    Size size, {
    required bool fullscreen,
  }) {
    final bool overlaySidebar = webBrowserSidebarOverlays(size: size);
    final bool compactHeight = size.height < kWebBrowserCompactHeight;
    final bool collapsed =
        _collapseAllowed(layout, size) && _collapse.collapsed;
    final Duration duration = fushiMotionDuration(context, FushiMotion.medium);
    final bool inCaption = _tabStripInCaption(context, layout, size);
    final double captionTop = MediaQuery.paddingOf(context).top;
    // 标签栏进了标题行：这一行要盖住标题栏让位高度（32），标签栏本身 36。
    final double stripHeight = inCaption
        ? math.max(kWebBrowserTabStripHeight, captionTop)
        : kWebBrowserTabStripHeight;

    final Widget chrome = fullscreen
        ? const SizedBox(width: double.infinity)
        : collapsed
        ? _buildMiniBar(context)
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              AnimatedContainer(
                duration: duration,
                curve: FushiMotion.standard,
                height: layout == WebBrowserShellLayout.topStrip
                    ? stripHeight
                    : 0,
                child: ClipRect(
                  child: OverflowBox(
                    alignment: Alignment.bottomCenter,
                    minHeight: stripHeight,
                    maxHeight: stripHeight,
                    child: _hiddenUnless(
                      layout == WebBrowserShellLayout.topStrip,
                      ColoredBox(
                        color: _tabStripColor(context),
                        child: Align(
                          alignment: Alignment.bottomCenter,
                          child: WebBrowserTabStrip(
                            tabs: _tabs.tabs,
                            callbacks: _tabCallbacks,
                            inCaption: inCaption,
                            captionInsets: inCaption
                                ? FushiDesktopTitleBar.captionReservedInsets(
                                    context,
                                  )
                                : EdgeInsets.zero,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              _buildTopBar(
                context,
                layout,
                overlaySidebar: overlaySidebar,
                compactHeight: compactHeight,
              ),
            ],
          );

    return <Widget>[
      // 标题栏让位垫块。标签栏进了标题行时高度归零（那一行由标签栏自己占）。
      if (!fullscreen)
        ColoredBox(
          color: _barColor(context),
          child: SizedBox(
            width: double.infinity,
            height: inCaption ? 0 : captionTop,
          ),
        ),
      ClipRect(
        child: FushiAnimatedSize(
          duration: duration,
          curve: FushiMotion.standard,
          alignment: Alignment.topCenter,
          child: chrome,
        ),
      ),
      if (!fullscreen) _progressLine(context),
    ];
  }

  /// 收起中的侧边栏 / 标签栏仍挂在树上（宽高过渡时内容跟着滑出），但收起后不能
  /// 被手柄 / 键盘焦点、读屏、指针摸到。
  Widget _hiddenUnless(bool shown, Widget child) => ExcludeFocus(
    excluding: !shown,
    child: ExcludeSemantics(
      excluding: !shown,
      child: IgnorePointer(ignoring: !shown, child: child),
    ),
  );

  bool _collapseAllowed(WebBrowserShellLayout layout, Size size) =>
      webBrowserToolbarCollapsible(layout: layout, size: size) &&
      webBrowserCollapseOnScroll(_prefs) &&
      !_addressFocus.hasFocus &&
      !_lookupOpen;

  /// 软键盘避让（本页不经 Scaffold，得自己做 Scaffold 的 resizeToAvoidBottomInset）：
  /// 整个壳底边让到键盘上方——竖屏底栏（地址栏）随键盘上移不被盖住，网页区域跟着
  /// 变矮（与浏览器 / 旧版 Scaffold 浏览页一致，网页里的输入框也露在键盘上方）。
  /// 键盘盖住了系统导航条，让位后底部安全区不再重复留白。布局形态仍按整窗尺寸判
  /// （[MediaQuery.sizeOf] 不含键盘），弹键盘不会在竖屏 / 宽屏两套壳之间来回切。
  ///
  /// 树形必须恒定：键盘开合时若在「裸 child」与「Padding 包 child」之间切换，父节点
  /// 类型一变整个壳（含各标签页的 InAppWebView）会被卸载重挂，网页随之重载、表单
  /// 输入丢失（Android 真机实测）。所以始终是同一个 Padding + MediaQuery，只改数值。
  Widget _avoidKeyboard(BuildContext context, Widget child) {
    final MediaQueryData media = MediaQuery.of(context);
    final double keyboard = media.viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: keyboard > 0 ? keyboard : 0),
      child: MediaQuery(
        data: keyboard > 0
            ? media
                  .removePadding(removeBottom: true)
                  .removeViewInsets(removeBottom: true)
            : media,
        child: child,
      ),
    );
  }

  /// 窄形态网页区上方的 chrome：状态栏让位垫块（网页全屏时收起）。
  List<Widget> _narrowTopChrome(
    BuildContext context, {
    required bool fullscreen,
  }) => <Widget>[
    if (!fullscreen)
      ColoredBox(
        color: Theme.of(context).colorScheme.surface,
        child: const SafeArea(bottom: false, child: SizedBox.shrink()),
      ),
  ];

  /// 窄形态网页区下方的 chrome：加载进度线 + 底栏（或滚动收起后的小地址条）。
  List<Widget> _narrowBottomChrome(BuildContext context, Size size) {
    final bool collapsed =
        _collapseAllowed(WebBrowserShellLayout.bottomBar, size) &&
        _collapse.collapsed;
    final Duration duration = fushiMotionDuration(context, FushiMotion.medium);
    return <Widget>[
      if (!collapsed) _progressLine(context),
      ClipRect(
        child: FushiAnimatedSize(
          duration: duration,
          curve: FushiMotion.standard,
          alignment: Alignment.bottomCenter,
          child: collapsed
              ? Padding(
                  padding: EdgeInsets.only(
                    bottom: MediaQuery.paddingOf(context).bottom,
                  ),
                  child: _buildMiniBar(context),
                )
              : _buildBottomBar(context),
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final Size size = MediaQuery.sizeOf(context);
    final WebBrowserShellLayout layout = webBrowserShellLayout(
      size: size,
      style: _tabStyle,
    );
    final WebBrowserTab? tab = _tabs.activeTab;
    final Color bg = FushiRoleColors.of(context).pageBackground;
    final Widget body = _avoidKeyboard(
      context,
      _buildShell(context, layout, size),
    );
    final Duration duration = fushiMotionDuration(context, FushiMotion.medium);
    // 网页全屏（站点全屏键被截成页内伪全屏）：页面已收起自己的 chrome、网页铺满
    // 整窗，桌面自绘顶栏也要一起收起——系统栏那一步（[_applySystemUi]）在桌面
    // 是 no-op，不登记的话窗口按钮组常驻在画面右上角（反馈 WtYMwfPjpe）。
    return FushiTitleBarContentFullscreenScope(
      enabled: tab?.fullscreen ?? false,
      // 标签栏画进了标题行：让标题栏把那一段命中让给标签栏。标签网格盖满整页时
      // 收回，空白标题行照旧能拖窗。
      child: FushiTitleBarPassthroughScope(
        enabled: !_gridOpen && _tabStripInCaption(context, layout, size),
        child: PopScope(
          // 系统返回 / 侧滑 / Esc：先关查词弹窗与临时层，再退网页历史，都退到头
          // 才离开浏览页。
          canPop: _backStep == WebBrowserBackStep.leavePage,
          onPopInvokedWithResult: (bool didPop, Object? _) {
            if (!didPop) _onBackBlocked();
          },
          // 快捷键的承接点必须是**能持焦的 scope**：Flutter 侧按键从 primaryFocus 往上
          // 冒泡，曾经这里是 `canRequestFocus: false` 的裸 Focus，地址栏回车 / Esc 后
          // `unfocus()` 把焦点交给路由 scope（在本节点之外），此后 Ctrl+F / Ctrl+T 等一律
          // 收不到。FocusScope 自己 autofocus，页内任何 unfocus 都落回它身上。
          // WebView 持 OS 焦点期间的按键仍走 DOM 键盘桥（[_ShortcutKeyBridge]）。
          //
          // 手柄：GamepadService 从 primaryFocus 往上派发 GamepadButtonIntent，这层
          // 只认绑到 webBrowser scope 的按钮，其余显式转发给祖先（裸 CallbackAction
          // 会让上溯停在本层，焦点导航 / B 返回上一级全失灵，见
          // [GamepadButtonForwardingAction]）。
          child: Actions(
            actions: <Type, Action<Intent>>{
              GamepadButtonIntent: GamepadButtonForwardingAction(
                ancestorContext: context,
                handle: handleGamepadButton,
              ),
            },
            child: FocusScope(
              debugLabel: 'web-browser-shortcuts',
              autofocus: true,
              skipTraversal: true,
              onKeyEvent: _onKeyEvent,
              child: SrsCardLookupHost(
                controller: _lookup,
                lookupEventSource: SrsLookupSource.other,
                pageOwnsBack: true,
                // 制卡来源：调用时现读前台标签页（无痕页返回 null，卡片不带来源）。
                cardSource: () {
                  final WebBrowserTab? active = _tabs.activeTab;
                  final WebBrowserCardSource? source = active == null
                      ? null
                      : webBrowserCardSourceOf(active);
                  return source == null
                      ? null
                      : (title: source.title, url: source.url);
                },
                child: Material(
                  color: bg,
                  child: Semantics(
                    label: tab == null || tab.displayTitle.isEmpty
                        ? t.web_browser_title
                        : tab.displayTitle,
                    container: true,
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        body,
                        IgnorePointer(
                          ignoring: !_gridOpen,
                          child: AnimatedSwitcher(
                            duration: duration,
                            switchInCurve: FushiMotion.enter,
                            switchOutCurve: FushiMotion.exit,
                            transitionBuilder:
                                (Widget child, Animation<double> animation) =>
                                    FadeTransition(
                                      opacity: fushiUnitClamped(animation),
                                      child: ScaleTransition(
                                        scale: Tween<double>(
                                          begin: 0.96,
                                          end: 1,
                                        ).animate(animation),
                                        child: child,
                                      ),
                                    ),
                            child: _gridOpen
                                ? WebBrowserTabGrid(
                                    tabs: _tabs.tabs,
                                    callbacks: _tabCallbacks,
                                    thumbnails: _thumbnails,
                                    onDone: () =>
                                        setState(() => _gridOpen = false),
                                  )
                                : const SizedBox.shrink(),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 浏览器入口页的样式契约。
///
/// - 「进入浏览器」尾部钮：MD3 是 40 的 secondaryContainer tonal 圆钮（与词典页
///   搜索栏尾部钮同形）；Apple / 墨水屏不铺底。
/// - 分节标题色：MD3 primary；Apple secondaryLabel。
/// - 站点头像：MD3 secondaryContainer tonal 圆；Apple 强调色 16% 淡底 + 强调色字。
@immutable
class _BrowserHomeStyle implements FushiSkinStyle {
  const _BrowserHomeStyle({
    required this.enterButtonFill,
    required this.onEnterButtonFill,
    required this.enterButtonConstraints,
    required this.sectionTitleColor,
    required this.avatarFill,
    required this.onAvatarFill,
  });

  factory _BrowserHomeStyle.of(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return fushiStyleBySkin<_BrowserHomeStyle>(
      context,
      material: () {
        final bool eink = isEinkTheme(context);
        return _BrowserHomeStyle(
          enterButtonFill: eink ? null : cs.secondaryContainer,
          onEnterButtonFill: eink ? null : cs.onSecondaryContainer,
          enterButtonConstraints: eink
              ? null
              : const BoxConstraints.tightFor(width: 40, height: 40),
          sectionTitleColor: cs.primary,
          avatarFill: cs.secondaryContainer,
          onAvatarFill: cs.onSecondaryContainer,
        );
      },
      apple: () {
        final FushiAppleColors apple = appleColorsOf(context);
        return _BrowserHomeStyle(
          enterButtonFill: null,
          onEnterButtonFill: null,
          enterButtonConstraints: null,
          sectionTitleColor: apple.secondaryLabel,
          avatarFill: apple.accent.withValues(alpha: 0.16),
          onAvatarFill: apple.accent,
        );
      },
    );
  }

  final Color? enterButtonFill;
  final Color? onEnterButtonFill;
  final BoxConstraints? enterButtonConstraints;
  final Color sectionTitleColor;
  final Color avatarFill;
  final Color onAvatarFill;
}
