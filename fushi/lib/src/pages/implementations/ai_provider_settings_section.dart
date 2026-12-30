/// 「AI」设置区：用户自配的大模型提供商增删改 + 每个功能用哪家的映射。
///
/// 形态与 `opds_server_settings_section.dart` 同构（本仓「用户自配服务器列表」的
/// 标准件）：草稿态 + 600ms 防抖落盘 + dispose 冲刷 pending + 校验不过的草稿在
/// 磁盘上保留上一次的有效版本（见 [_AiProviderSettingsSectionState._saveValidDrafts]）。
/// 校验判据**一律委托给 [AiProviderConfig] 的构造器**——在 UI 里再抄一份
/// URL/HTTP 放行判据必然与它漂移，而漂移的结果是「界面说没问题、保存后条目却
/// 消失了」。
///
/// 与 OPDS 那份的两处差别：
/// - AI 提供商之间**协议不同**，所以多一个协议下拉；内置预设的协议是厂商事实，
///   锁死不给改，只有「自定义」预设才开放（改错等于直接把这家配废）。
/// - 多一层「功能 → 提供商」的映射。删掉一家提供商时必须同步清理映射
///   （[AiFeatureAssignments.withoutProvider]），否则映射悬空——调用方那边虽然
///   已经会退化成「未指派」，但设置界面会继续显示一个指向空气的选择。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show mapEquals;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi/src/pages/implementations/ai_agent_route_section.dart';
import 'package:fushi_engine/ai/ai_key_rotation.dart';
import 'package:fushi_engine/ai/ai_model_pricing.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/ai_relay.dart';
import 'package:fushi_engine/ai/ai_upstream_model.dart';
import 'package:fushi/src/ai/ai_failure_text.dart';
import 'package:fushi/src/ai/ai_interconnect_relay.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/video_remote_targets.dart'
    show InterconnectHostTarget;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/app_state_read_audit.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/settings/settings_destination.dart'
    show SettingsSectionPresentation;
import 'package:fushi/src/settings/settings_section_container.dart';
import 'package:fushi/src/settings/settings_schema_widgets.dart'
    show SettingsSectionFooter;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_finger.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart'
    show isDesktopPlatform;
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/settings/settings_kit_core.dart';

import 'package:fushi/src/utils/components/fushi_skin.dart';
// 历史上 aiFailureText 住在这里，五处调用方按 `show aiFailureText` 从本文件引；
// 搬到 lib/src/ai/ 后保留这条再导出，不逐个改调用方。
export 'package:fushi/src/ai/ai_failure_text.dart' show aiFailureText;

/// 输入停止多久后落盘（与 OPDS / Torznab 段同值）。
const Duration _kSaveDebounce = Duration(milliseconds: 600);

/// 调用客户端的构造口子。默认 [AiChatClient] 自己走
/// `createAppHttpIoClient()`（统一出站装配点）；测试注入假客户端，不打真网。
typedef AiChatClientFactory = AiChatClient Function();

/// 「添加提供商 › 互联主机」列出可选主机的口子。默认按 [kAiRelayCapability] 探测
/// 已配对主机（[probeAiRelayHostTargets]）；测试注入固定清单。
typedef AiRelayHostProbe = Future<List<InterconnectHostTarget>> Function();

/// 预设选择器里「互联主机」那一项的哨兵（不在 [kAiProviderPresets] 里：它没有地址
/// 与协议，选中后改走选主机的流程）。
const AiProviderPreset _kInterconnectPickerEntry = AiProviderPreset(
  id: kAiInterconnectPresetId,
  displayName: '',
  protocol: AiWireProtocol.openAiCompatible,
  baseUrl: '',
);

class AiProviderSettingsSection extends ConsumerStatefulWidget {
  const AiProviderSettingsSection({
    super.key,
    this.clientFactory,
    this.relayHostProbe,
    this.relayTransport,
  });

  final AiChatClientFactory? clientFactory;

  /// null = 探测本机配对表里的主机。
  final AiRelayHostProbe? relayHostProbe;

  /// 拉主机提供商清单用的出口；null = 全局 [aiRelayTransport]。
  final AiRelayTransport? relayTransport;

  @override
  ConsumerState<AiProviderSettingsSection> createState() =>
      _AiProviderSettingsSectionState();
}

class _AiProviderSettingsSectionState
    extends ConsumerState<AiProviderSettingsSection> {
  List<_AiProviderDraft> _drafts = <_AiProviderDraft>[];
  bool _loaded = false;
  Timer? _saveDebounce;

  /// build 期抓住的 AppModel。
  ///
  /// **不能**在 [dispose] 里 `ref.read`：那时 element 已经 deactivated，
  /// Riverpod 会抛「Looking up a deactivated widget's ancestor is unsafe」。而
  /// dispose 里的 flush 恰恰只在「用户在防抖窗口内切走页面」时才跑，也就是说那条
  /// 路径**必然**走到这里，用 ref 的写法在生产里 100% 触发并吞掉用户那次编辑。
  AppModel? _appModel;

  /// 每家的「测试连接 / 拉模型」结果（key = draft.id）。
  final Map<String, _ProbeState> _probes = <String, _ProbeState>{};

  /// 每家拉回来的模型（key = draft.id），带上游给的显示名 / 收图能力 / 单价。
  final Map<String, List<AiUpstreamModel>> _models =
      <String, List<AiUpstreamModel>>{};

  /// 互联主机提供商：拉回来的主机提供商清单（key = draft.id）。
  final Map<String, AiRelayProviderList> _relayProviders =
      <String, AiRelayProviderList>{};

  /// 「模型」字段的 controller（key = draft.id）。
  ///
  /// 这个字段必须能被**程序**改值（从拉回来的候选里挑一个），而 `initialValue`
  /// 只在第一次 build 生效——BUG-2618 的直接表现就是：选完候选，上面的输入框
  /// 纹丝不动，界面上两处显示着不同的模型名，而落盘的是用户看不见的那一个。
  final Map<String, TextEditingController> _modelControllers =
      <String, TextEditingController>{};

  /// 「价格」各字段的 controller（key = draft.id → 字段 id，见 [_pricingTexts]）。
  ///
  /// 与「模型」同一个理由：选中上游模型时单价与币种由**程序**改写（上游给了价目
  /// 就整组换成新模型的），吃 `initialValue` 的输入框跟不上，界面会显示着旧模型的
  /// 价格、落盘的却是新的——BUG-2618 的同型错误。
  final Map<String, Map<String, TextEditingController>> _pricingControllers =
      <String, Map<String, TextEditingController>>{};

  /// 功能 → 提供商映射：没有草稿态，每次都读落盘真值（`fushi_cli ai assign`
  /// 等别处写入后页面立即看到，改动也总是基于最新值，不会拿旧快照整体覆盖）。
  AiFeatureAssignments get _assignments => readWithoutSubscribing(
    '_onPrefsChanged 随每一次偏好变化重建本页',
    () =>
        _appModel?.prefsRepo.storedAiFeatureAssignments ??
        const AiFeatureAssignments(),
  );

  /// 上次与磁盘对齐时每家的落盘版本（id → `toJson` 编码）。
  ///
  /// 页面持有可编辑的草稿，而提供商清单也会被页面之外改（`fushi_cli ai add/set/rm`）。
  /// 以前保存是「按草稿整份覆盖」，于是页面开着时别处的改动会被陈旧草稿悄悄抹掉。
  /// 现在用这份基线区分「用户在页面里改过的草稿」与「没碰过的草稿」：没碰过的跟着
  /// 磁盘刷新（[_syncFromStore]），保存时只写改过的那几家（[_saveValidDrafts]）。
  Map<String, String> _baseline = <String, String>{};

  /// 正在监听的偏好仓（落盘变更 → 刷新未改动的草稿）。
  PreferencesRepository? _listenedPrefs;

  @override
  void dispose() {
    _listenedPrefs?.removeListener(_onPrefsChanged);
    final bool pending = _saveDebounce?.isActive ?? false;
    _saveDebounce?.cancel();
    // 用户在防抖窗口内切走页面时不能把这次编辑吞掉。
    if (pending) unawaited(_saveValidDrafts());
    for (final TextEditingController controller in _modelControllers.values) {
      controller.dispose();
    }
    for (final Map<String, TextEditingController> fields
        in _pricingControllers.values) {
      for (final TextEditingController controller in fields.values) {
        controller.dispose();
      }
    }
    super.dispose();
  }

  static String _encodeConfig(AiProviderConfig config) =>
      jsonEncode(config.toJson());

  /// 草稿相对基线改过（含从没落过盘的新草稿、地址改到一半的无效草稿）。
  bool _draftDirty(_AiProviderDraft draft) {
    final String? base = _baseline[draft.id];
    final AiProviderConfig? config = draft.toConfig();
    return base == null || config == null || _encodeConfig(config) != base;
  }

  void _onPrefsChanged() {
    final AppModel? appModel = _appModel;
    if (!mounted || appModel == null || !_loaded) return;
    setState(() => _syncFromStore(appModel.prefsRepo));
  }

  /// 把磁盘上别处写入的变化并进草稿：没改过的草稿换成磁盘版本、别处新增的补上、
  /// 别处删掉且本地没改过的去掉；用户正在改的草稿原样保留（以用户为准）。
  void _syncFromStore(PreferencesRepository prefs) {
    final List<AiProviderConfig> persisted = prefs.aiProviders;
    final Map<String, String> now = <String, String>{
      for (final AiProviderConfig config in persisted)
        config.id: _encodeConfig(config),
    };
    if (mapEquals(now, _baseline)) return;
    final Map<String, _AiProviderDraft> byId = <String, _AiProviderDraft>{
      for (final _AiProviderDraft draft in _drafts) draft.id: draft,
    };
    final List<_AiProviderDraft> next = <_AiProviderDraft>[];
    for (final AiProviderConfig config in persisted) {
      final _AiProviderDraft? draft = byId.remove(config.id);
      if (draft == null) {
        // 基线里有、草稿里没有 = 本地刚删、还没落盘；否则是别处新增。
        if (!_baseline.containsKey(config.id)) {
          next.add(_AiProviderDraft.fromConfig(config));
        }
        continue;
      }
      if (_draftDirty(draft)) {
        next.add(draft);
        continue;
      }
      next.add(_AiProviderDraft.fromConfig(config));
      if (now[config.id] != _baseline[config.id]) {
        _probes.remove(config.id);
        _models.remove(config.id);
        _modelControllers[config.id]?.text = config.model;
        _syncPricingControllers(config.id, config.pricing);
      }
    }
    for (final _AiProviderDraft draft in byId.values) {
      if (_baseline.containsKey(draft.id) && !_draftDirty(draft)) {
        // 别处删掉、本地没改过：跟着删。
        _probes.remove(draft.id);
        _models.remove(draft.id);
        _modelControllers.remove(draft.id)?.dispose();
        _disposePricingControllers(draft.id);
        continue;
      }
      next.add(draft);
    }
    _drafts = next;
    _baseline = now;
  }

  @override
  Widget build(BuildContext context) {
    final AppModel appModel = ref.watch(appProvider.notifier);
    _appModel = appModel;
    final PreferencesRepository prefs = appModel.prefsRepo;
    if (!identical(_listenedPrefs, prefs)) {
      _listenedPrefs?.removeListener(_onPrefsChanged);
      _listenedPrefs = prefs..addListener(_onPrefsChanged);
    }
    if (!_loaded) {
      _loaded = true;
      final List<AiProviderConfig> persisted = readWithoutSubscribing(
        '载入编辑草稿；之后的变化由 _onPrefsChanged 合进草稿',
        () => appModel.prefsRepo.aiProviders,
      );
      _drafts = <_AiProviderDraft>[
        for (final AiProviderConfig config in persisted)
          _AiProviderDraft.fromConfig(config),
      ];
      _baseline = <String, String>{
        for (final AiProviderConfig config in persisted)
          config.id: _encodeConfig(config),
      };
    }

    // 与同页 schema 段同一套分组（MD3 分段卡 / Apple inset grouped）：渲染器已经
    // 给整列加了详情页左右留白，这里不再自己缩进一层。
    return Column(
      key: const ValueKey<String>('ai-provider-settings'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // 总配置（外层常显）：默认提供商 + 每家一行（名称 / 模型 / 状态 /
        // chevron，点进去是这家的编辑页 [_openEditor]）+ 末行「添加提供商」。
        // 2026-10-08 所有者：「外面只放一个总配置，各功能的单独配置点开展开」。
        AdaptiveSettingsSection(
          key: const ValueKey<String>('ai-provider-list'),
          title: t.ai_providers_section,
          children: <Widget>[
            _defaultProviderRow(),
            for (int index = 0; index < _drafts.length; index++)
              _providerRow(index),
            AdaptiveSettingsRow(
              key: const ValueKey<String>('ai-provider-add'),
              icon: FushiIcons.add,
              showIcon: true,
              title: t.ai_provider_add,
              onTap: () => unawaited(_pickPresetAndAdd()),
            ),
          ],
        ),
        SettingsSectionFooter(
          _drafts.isEmpty
              ? '${t.ai_provider_empty}\n${t.ai_providers_section_summary}'
              : t.ai_providers_section_summary,
          key: _drafts.isEmpty
              ? const ValueKey<String>('ai-provider-empty')
              : null,
        ),
        // 各功能的单独指派：默认折叠（展开状态按设备记住），收起时摘要报
        // 「几项单独指定了」；展开后每个功能一条选择行，单独指定过的行首带
        // 「改过默认值」圆点 + 行尾「恢复默认」（= 跟随默认提供商）。
        SettingsSectionContainer(
          key: const ValueKey<String>('ai-feature-list'),
          id: 'ai.feature_overrides',
          title: t.ai_features_section,
          summary: _featureOverridesSummary(),
          presentation: SettingsSectionPresentation.collapsed,
          children: <Widget>[
            for (final AiFeature feature in AiFeature.values)
              if (_featureAvailableOnThisStore(feature)) _featureRow(feature),
          ],
        ),
        SettingsSectionFooter(t.ai_features_section_summary),
        // 外部 AI 只经本机控制通道（命令行 / MCP）进来，那条通道只在桌面启动：手机、
        // 平板上没有东西会读这份选择。与「外部访问」一组同一个判据。
        if (isDesktopPlatform)
          AiAgentRouteSection(
            routes: readWithoutSubscribing(
              '_onPrefsChanged 随每一次偏好变化重建本页',
              () => prefs.aiAgentRoutes,
            ),
            featureTitle: _featureTitle,
            onChanged: (AiAgentRoutes routes) =>
                unawaited(prefs.setAiAgentRoutes(routes)),
          ),
      ],
    );
  }

  /// 折叠头的摘要：单独指定（含「不使用 AI」）了几个功能；一个都没有就说全部跟随
  /// 默认。只数本平台列出的功能行，与展开后看到的行数同口径。
  String _featureOverridesSummary() {
    final int count = AiFeature.values
        .where(_featureAvailableOnThisStore)
        .where((AiFeature f) => _assignments.providerIdFor(f) != null)
        .length;
    return count == 0
        ? t.ai_feature_overrides_none
        : t.ai_feature_overrides_count(n: count);
  }

  /// 「AI 下载」属于下载中心 + 在线发现两类 App Store 合规受限能力：入口与
  /// 设置分类都已按 [StoreRestrictedCapability] 门控，指派行也不能漏——它的文案
  /// 写着「然后下载或订阅」，iOS 上留这一行等于把被拆掉的能力写在审核员眼前。
  /// 判据只在 store_compliance.dart 写一次，这里只是消费。
  static bool _featureAvailableOnThisStore(AiFeature feature) =>
      feature != AiFeature.acquire ||
      (StoreRestrictedCapability.downloads.isAvailable &&
          StoreRestrictedCapability.externalDiscovery.isAvailable);

  // ---------------------------------------------------------------------------
  // 提供商列表行 + 编辑页
  // ---------------------------------------------------------------------------

  /// 列表里的一家：图标 / 名称 / 模型（副标题）/ 状态 / chevron，点进编辑页。
  Widget _providerRow(int index) {
    final _AiProviderDraft draft = _drafts[index];
    // 状态标只有一个判据：[AiProviderConfig.isUsable]。
    final bool ready = draft.toConfig()?.isUsable ?? false;
    final String model = draft.model.trim();
    return AdaptiveSettingsRow(
      key: ValueKey<String>('ai-provider-${draft.id}'),
      icon: _presetIcon(draft),
      showIcon: true,
      title: draft.displayName,
      subtitle: model.isEmpty ? draft.presetDisplayName : model,
      subtitleMaxLines: 1,
      onTap: () => unawaited(_openEditor(draft.id)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 160),
            child: Text(
              ready ? t.ai_provider_ready : t.ai_provider_incomplete,
              key: ValueKey<String>('ai-provider-$index-status'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              // 就绪是次要灰字（与系统设置行尾的当前值同色）；没配全才上警告色。
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: ready
                    ? fushiNeutralSecondaryForeground(context)
                    : fushiStatusColor(context, FushiStatusTone.warning),
              ),
            ),
          ),
          const SizedBox(width: 6),
          const FushiRowChevron(),
        ],
      ),
    );
  }

  /// 互联主机是服务器图标，本地服务（Ollama / LM Studio）是电脑，其余是云端 API。
  static IconData _presetIcon(_AiProviderDraft draft) => draft.relay != null
      ? FushiIcons.server
      : (aiProviderPresetById(draft.presetId)?.isLocal ?? false)
      ? FushiIcons.devices
      : FushiIcons.cloud;

  /// 编辑页跟随本 State 重建：草稿 / 探测结果 / 模型候选都只活在这里（防抖落盘与
  /// dispose 冲刷照旧由本 State 负责），编辑页只是另一处渲染。每次 [setState]
  /// 都会推进它（见下方覆写）。
  ///
  /// 不 dispose：编辑页的监听者可能比本 State 晚一帧摘除，一个整数 notifier
  /// 留给 GC 即可。
  final ValueNotifier<int> _editorRevision = ValueNotifier<int>(0);

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _editorRevision.value++;
  }

  /// 推入一家的编辑页（系统设置「账户 › 某账户」的形态）。
  Future<void> _openEditor(String draftId) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext pageContext) => ValueListenableBuilder<int>(
          valueListenable: _editorRevision,
          builder: (BuildContext pageContext, int _, Widget? __) =>
              _buildEditorPage(pageContext, draftId),
        ),
      ),
    );
  }

  Widget _buildEditorPage(BuildContext pageContext, String draftId) {
    final int index = _drafts.indexWhere(
      (_AiProviderDraft d) => d.id == draftId,
    );
    // 已删除（删除按钮先 pop 再删，这里只兜退场动画那几帧）。
    if (index < 0) return const SizedBox.shrink();
    final _AiProviderDraft draft = _drafts[index];
    final FushiDesignTokens tokens = FushiDesignTokens.of(pageContext);
    final double inset = settingsDetailHorizontalInset(pageContext);
    // 设置子页统一壳（settings kit）：浮动页头 + 分组跳转条（编辑表单的
    // 连接 / 请求方式 / 自检等分组 ≥ 2 时自动出现）。
    return SettingsKitScaffold(
      title: draft.displayName,
      leadingIcon: FushiIcons.ai,
      leadingTone: SettingsIconTone.purple,
      // 正文滚到叠放的页头底下：顶部内边距加上壳的页头让位。
      bodyConsumesTopPadding: true,
      bodyBuilder:
          (
            BuildContext context,
            ScrollController controller,
            SettingsSectionSpy spy,
          ) => ListView(
            controller: controller,
            key: ValueKey<String>('ai-provider-editor-${draft.id}'),
            padding: EdgeInsets.fromLTRB(
              inset,
              tokens.spacing.gap + MediaQuery.paddingOf(context).top,
              inset,
              tokens.spacing.page + bottomSafeInsetOf(pageContext),
            ),
            children: <Widget>[_providerEditor(pageContext, index)],
          ),
    );
  }

  /// 一家提供商的编辑表单：启用 / 连接（名称、密钥、地址、模型）/ 请求方式
  /// （协议、推理、明文 HTTP）/ 自检，最后是删除。都是共享设置分组里的标准行。
  Widget _providerEditor(BuildContext pageContext, int index) {
    if (_drafts[index].relay != null) {
      return _relayProviderEditor(pageContext, index);
    }
    final _AiProviderDraft draft = _drafts[index];
    final AiProviderConfig? config = draft.toConfig();
    final _ProbeState? probe = _probes[draft.id];
    final bool busy = probe?.running ?? false;
    // 内置预设的协议是厂商事实，锁死；只有「自定义」才让用户自己选。
    final bool protocolLocked = draft.presetId != kAiCustomPresetId;
    final double rowInset = FushiDesignTokens.of(
      pageContext,
    ).spacing.rowHorizontal;
    // 输入框行交给分组排成表单行，其余（带开关 / 删除钮的组合行）按行内边距排
    // （[SettingsGroupField.row]）。
    Widget field(Widget child) => SettingsGroupField.row(
      child,
      padding: EdgeInsets.fromLTRB(rowInset, 12, rowInset, 10),
    );

    return Column(
      key: ValueKey<String>('ai-provider-${draft.id}-editor'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AdaptiveSettingsSection(
          children: <Widget>[
            AdaptiveSettingsSwitchRow(
              key: ValueKey<String>('ai-provider-$index-enabled'),
              title: t.ai_provider_enabled,
              subtitle: (config?.isUsable ?? false)
                  ? t.ai_provider_ready
                  : t.ai_provider_incomplete,
              value: draft.enabled,
              onChanged: (bool value) =>
                  _update(index, draft.copyWith(enabled: value)),
            ),
          ],
        ),
        AdaptiveSettingsSection(
          title: draft.presetDisplayName,
          children: <Widget>[
            field(
              _textField(
                key: ValueKey<String>('ai-provider-$index-name'),
                label: t.ai_provider_name,
                initialValue: draft.name,
                onChanged: (String value) =>
                    _update(index, draft.copyWith(name: value)),
              ),
            ),
            for (int pos = 0; pos < draft.apiKeys.length; pos++)
              KeyedSubtree(
                // 身份跟着这把 key 走（uid），不跟位置：删掉前面一把时，后面
                // 那把的输入框不能沿用前一把的 initialValue。
                key: ValueKey<String>(
                  'ai-provider-${draft.id}-key-${draft.apiKeys[pos].uid}',
                ),
                child: field(_apiKeyField(pageContext, index, draft, pos)),
              ),
            AdaptiveSettingsRow(
              key: ValueKey<String>('ai-provider-$index-api-key-add'),
              icon: FushiIcons.add,
              showIcon: true,
              title: t.ai_provider_api_keys_add,
              onTap: () => _update(
                index,
                draft.copyWith(
                  apiKeys: <_AiKeyDraft>[...draft.apiKeys, _AiKeyDraft.empty()],
                ),
              ),
            ),
            field(
              _textField(
                key: ValueKey<String>('ai-provider-$index-base-url'),
                label: t.ai_provider_base_url,
                initialValue: draft.baseUrl,
                keyboardType: TextInputType.url,
                errorText: draft.baseUrlError,
                onChanged: (String value) =>
                    _update(index, draft.copyWith(baseUrl: value)),
              ),
            ),
            field(
              _textField(
                key: ValueKey<String>('ai-provider-$index-model'),
                label: t.ai_provider_model,
                controller: _modelController(draft),
                hintText: t.ai_provider_model_hint,
                // 候选长在字段自己身上，不另起一行下拉（见 [_modelPickerButton]）。
                suffixIcon: _modelPickerButton(index, draft),
                onChanged: (String value) =>
                    _update(index, draft.copyWith(model: value)),
              ),
            ),
            field(
              _textField(
                key: ValueKey<String>('ai-provider-$index-rate-limit'),
                label: t.ai_provider_rate_limit,
                hintText: t.ai_provider_rate_limit_hint,
                initialValue: draft.requestsPerMinute > 0
                    ? '${draft.requestsPerMinute}'
                    : '',
                keyboardType: TextInputType.number,
                // 空 / 0 / 非数字一律按不限（与配置解析同口径）。
                onChanged: (String value) => _update(
                  index,
                  draft.copyWith(
                    requestsPerMinute: int.tryParse(value.trim()) ?? 0,
                  ),
                ),
              ),
            ),
          ],
        ),
        SettingsSectionFooter(t.ai_provider_api_keys_summary),
        AdaptiveSettingsSection(
          title: t.ai_provider_pricing,
          children: <Widget>[
            for (final (
                  String id,
                  String label,
                  double? value,
                  AiModelPricing Function(double?) apply,
                )
                in <
                  (String, String, double?, AiModelPricing Function(double?))
                >[
                  (
                    'input',
                    t.ai_provider_price_input,
                    draft.pricing.inputPerMillion,
                    (double? v) =>
                        draft.pricing.copyWith(inputPerMillion: () => v),
                  ),
                  (
                    'output',
                    t.ai_provider_price_output,
                    draft.pricing.outputPerMillion,
                    (double? v) =>
                        draft.pricing.copyWith(outputPerMillion: () => v),
                  ),
                  (
                    'cache-read',
                    t.ai_provider_price_cache_read,
                    draft.pricing.cacheReadPerMillion,
                    (double? v) =>
                        draft.pricing.copyWith(cacheReadPerMillion: () => v),
                  ),
                  (
                    'cache-write',
                    t.ai_provider_price_cache_write,
                    draft.pricing.cacheWritePerMillion,
                    (double? v) =>
                        draft.pricing.copyWith(cacheWritePerMillion: () => v),
                  ),
                ])
              field(
                _textField(
                  key: ValueKey<String>('ai-provider-$index-price-$id'),
                  label: label,
                  controller: _pricingController(
                    draft.id,
                    id,
                    _priceText(value),
                  ),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  // 空 / 非数字 / 负数一律按没填（与配置解析同口径）。
                  onChanged: (String text) => _update(
                    index,
                    draft.copyWith(pricing: apply(parseAiPrice(text))),
                  ),
                ),
              ),
            field(
              _textField(
                key: ValueKey<String>('ai-provider-$index-price-currency'),
                label: t.ai_provider_price_currency,
                controller: _pricingController(
                  draft.id,
                  'currency',
                  draft.pricing.currency,
                ),
                hintText: kAiDefaultPricingCurrency,
                onChanged: (String text) => _update(
                  index,
                  draft.copyWith(
                    pricing: draft.pricing.copyWith(currency: text),
                  ),
                ),
              ),
            ),
          ],
        ),
        SettingsSectionFooter(t.ai_provider_pricing_summary),
        AdaptiveSettingsSection(
          children: <Widget>[
            KeyedSubtree(
              key: ValueKey<String>('ai-provider-$index-protocol'),
              child: AdaptiveSettingsRow(
                title: t.ai_provider_protocol,
                // 内置预设锁死协议：厂商端点的 wire 形状不是用户偏好，只读显示。
                subtitle: protocolLocked ? t.ai_provider_protocol_locked : null,
                trailing: protocolLocked
                    ? Text(
                        draft.protocol.displayName,
                        style: Theme.of(pageContext).textTheme.bodyMedium
                            ?.copyWith(
                              color: fushiNeutralSecondaryForeground(
                                pageContext,
                              ),
                            ),
                      )
                    : _AiChoiceButton(
                        semanticLabel: t.ai_provider_protocol,
                        labels: <String>[
                          for (final AiWireProtocol protocol
                              in AiWireProtocol.values)
                            protocol.displayName,
                        ],
                        selectedIndex: draft.protocol.index,
                        onChanged: (int value) => _update(
                          index,
                          draft.copyWith(
                            protocol: AiWireProtocol.values[value],
                          ),
                        ),
                      ),
              ),
            ),
            // 可选项只列这家真能生效的（[aiReasoningChoices]）：所配模型不收档位
            // （Anthropic / Gemini 协议、OpenAI 官方的非推理模型）时没有 low / medium
            // / high——显示「低」却不生效，或者生效了让请求 400（BUG-5468）；端点不认得
            // 关闭开关时没有「关闭」——「默认」不等于关闭（BUG-6365）。只剩「默认」时
            // 不显示这一行。存着的档位不清，换回能用的配置时原样回来。
            if (aiReasoningChoices(
                  protocol: draft.protocol,
                  baseUrl: Uri.tryParse(draft.baseUrl.trim()) ?? Uri(),
                  model: draft.model,
                )
                case final List<AiReasoningEffort> choices
                when choices.length > 1)
              ..._reasoningRows(index, draft, choices),
            KeyedSubtree(
              key: ValueKey<String>('ai-provider-$index-tool-calling'),
              child: AdaptiveSettingsRow(
                title: t.ai_provider_tool_calling,
                trailing: _AiChoiceButton(
                  semanticLabel: t.ai_provider_tool_calling,
                  labels: <String>[
                    for (final AiToolCallingOverride o
                        in AiToolCallingOverride.values)
                      switch (o) {
                        AiToolCallingOverride.followPreset =>
                          t.ai_provider_tool_calling_auto,
                        AiToolCallingOverride.forceOn =>
                          t.ai_provider_tool_calling_on,
                        AiToolCallingOverride.forceOff =>
                          t.ai_provider_tool_calling_off,
                      },
                  ],
                  selectedIndex: draft.toolCallingOverride.index,
                  onChanged: (int value) => _update(
                    index,
                    draft.copyWith(
                      toolCallingOverride: AiToolCallingOverride.values[value],
                    ),
                  ),
                ),
              ),
            ),
            AdaptiveSettingsSwitchRow(
              key: ValueKey<String>('ai-provider-$index-accepts-images'),
              title: t.ai_provider_accepts_images,
              subtitle: t.ai_provider_accepts_images_summary,
              value: draft.acceptsImages,
              onChanged: (bool value) =>
                  _update(index, draft.copyWith(acceptsImages: value)),
            ),
            AdaptiveSettingsSwitchRow(
              key: ValueKey<String>('ai-provider-$index-allow-http'),
              title: t.ai_provider_allow_http,
              subtitle: t.ai_provider_allow_http_summary,
              value: draft.allowInsecureHttp,
              onChanged: (bool value) =>
                  _update(index, draft.copyWith(allowInsecureHttp: value)),
            ),
          ],
        ),
        AdaptiveSettingsSection(
          children: <Widget>[
            AdaptiveSettingsRow(
              key: ValueKey<String>('ai-provider-$index-fetch-models'),
              icon: FushiIcons.download,
              showIcon: true,
              title: t.ai_provider_models_fetch,
              // 地址还没填成合法 URL 时这一行不可点，而不是点了再报通用错误。
              onTap: config == null || busy
                  ? null
                  : () => unawaited(_fetchModels(draft)),
            ),
            AdaptiveSettingsRow(
              key: ValueKey<String>('ai-provider-$index-test'),
              icon: FushiIcons.wifi,
              showIcon: true,
              title: t.ai_provider_test,
              // 「测试连接」对所配模型发一次最小问答（见 [_testConnection]）：
              // listModels 验不出模型名拼错 / 未开通 / 端点不支持 chat。
              onTap: config == null || busy
                  ? null
                  : () => unawaited(_testConnection(draft)),
              trailing: busy
                  ? const SizedBox.square(
                      dimension: 18,
                      child: FushiCircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
            ),
          ],
        ),
        if (probe != null && !probe.running)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            // 成功走状态绿（MD3 按主色 harmonize / Apple systemGreen），失败走
            // 错误色——语义只上在图标上，底是中性提示块。
            child: FushiInlineNotice(
              key: ValueKey<String>('ai-provider-$index-probe-result'),
              severity: probe.ok
                  ? FushiNoticeSeverity.success
                  : FushiNoticeSeverity.error,
              message: probe.message,
            ),
          ),
        Center(
          child: FushiTextButton.icon(
            key: ValueKey<String>('ai-provider-$index-delete'),
            destructive: true,
            onPressed: () {
              // 先退出编辑页再删：编辑页按 id 渲染，删在前会闪一帧空页。
              Navigator.of(pageContext).pop();
              _delete(index);
            },
            icon: const FushiIcon(FushiIcons.delete),
            label: Text(t.ai_provider_delete),
          ),
        ),
      ],
    );
  }

  /// 互联主机提供商的编辑页：启用 / 名称 / 主机上的哪家提供商 / 测试连接 / 删除。
  /// 地址、key、模型、协议、限频都在主机上，这里一个都不给填。
  Widget _relayProviderEditor(BuildContext pageContext, int index) {
    final _AiProviderDraft draft = _drafts[index];
    final AiProviderConfig? config = draft.toConfig();
    final _ProbeState? probe = _probes[draft.id];
    final bool busy = probe?.running ?? false;
    final double rowInset = FushiDesignTokens.of(
      pageContext,
    ).spacing.rowHorizontal;
    return Column(
      key: ValueKey<String>('ai-provider-${draft.id}-editor'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AdaptiveSettingsSection(
          children: <Widget>[
            AdaptiveSettingsSwitchRow(
              key: ValueKey<String>('ai-provider-$index-enabled'),
              title: t.ai_provider_enabled,
              subtitle: (config?.isUsable ?? false)
                  ? t.ai_provider_ready
                  : t.ai_provider_incomplete,
              value: draft.enabled,
              onChanged: (bool value) =>
                  _update(index, draft.copyWith(enabled: value)),
            ),
          ],
        ),
        AdaptiveSettingsSection(
          title: t.ai_provider_preset_interconnect,
          children: <Widget>[
            Padding(
              padding: EdgeInsets.fromLTRB(rowInset, 12, rowInset, 10),
              child: _textField(
                key: ValueKey<String>('ai-provider-$index-name'),
                label: t.ai_provider_name,
                initialValue: draft.name,
                onChanged: (String value) =>
                    _update(index, draft.copyWith(name: value)),
              ),
            ),
            AdaptiveSettingsRow(
              key: ValueKey<String>('ai-provider-$index-relay-provider'),
              icon: FushiIcons.ai,
              showIcon: true,
              title: t.ai_relay_host_provider,
              subtitle: _relayChoiceLabel(draft),
              subtitleMaxLines: 2,
              onTap: busy
                  ? null
                  : () => unawaited(_pickRelayProvider(pageContext, draft.id)),
            ),
          ],
        ),
        SettingsSectionFooter(t.ai_relay_editor_summary),
        AdaptiveSettingsSection(
          children: <Widget>[
            AdaptiveSettingsRow(
              key: ValueKey<String>('ai-provider-$index-test'),
              icon: FushiIcons.wifi,
              showIcon: true,
              title: t.ai_provider_test,
              onTap: config == null || busy
                  ? null
                  : () => unawaited(_testConnection(draft)),
              trailing: busy
                  ? const SizedBox.square(
                      dimension: 18,
                      child: FushiCircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
            ),
          ],
        ),
        if (probe != null && !probe.running)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: FushiInlineNotice(
              key: ValueKey<String>('ai-provider-$index-probe-result'),
              severity: probe.ok
                  ? FushiNoticeSeverity.success
                  : FushiNoticeSeverity.error,
              message: probe.message,
            ),
          ),
        Center(
          child: FushiTextButton.icon(
            key: ValueKey<String>('ai-provider-$index-delete'),
            destructive: true,
            onPressed: () {
              Navigator.of(pageContext).pop();
              _delete(index);
            },
            icon: const FushiIcon(FushiIcons.delete),
            label: Text(t.ai_provider_delete),
          ),
        ),
      ],
    );
  }

  /// 「主机上的提供商」当前选择的文案：主机默认 / 那家的名字，后跟模型名快照。
  String _relayChoiceLabel(_AiProviderDraft draft) {
    final AiRelayTarget relay = draft.relay!;
    final AiRelayProviderList? list = _relayProviders[draft.id];
    final String choice;
    if (relay.providerId == null) {
      final String? defaultName = list?.byId(list.defaultProviderId)?.name;
      choice = defaultName == null
          ? t.ai_relay_host_default
          : t.ai_relay_host_default_with(name: defaultName);
    } else {
      choice = list?.byId(relay.providerId)?.name ?? relay.providerId!;
    }
    final String model = draft.model.trim();
    return model.isEmpty ? choice : '$choice · $model';
  }

  _AiProviderDraft? _draftById(String id) =>
      _drafts.where((_AiProviderDraft d) => d.id == id).firstOrNull;

  /// 拉 [draftId] 指向的那台主机的提供商清单（失败落进自检结果框）。成功时按当前
  /// 选择刷新能力快照（模型名 / 工具调用 / 收图），返回清单；失败返回 null。
  Future<AiRelayProviderList?> _loadRelayProviders(String draftId) async {
    final AiRelayTarget? relay = _draftById(draftId)?.relay;
    if (relay == null) return null;
    setState(() => _probes[draftId] = const _ProbeState.running());
    try {
      final AiRelayProviderList list = await fetchAiRelayProviders(
        relay.hostId,
        transport: widget.relayTransport,
      );
      if (!mounted) return null;
      setState(() {
        _relayProviders[draftId] = list;
        _probes.remove(draftId);
      });
      final AiRelayTarget? now = _draftById(draftId)?.relay;
      if (now != null) _applyRelayChoice(draftId, now.providerId, list);
      return list;
    } on AiChatFailure catch (failure) {
      if (!mounted) return null;
      setState(
        () => _probes[draftId] = _ProbeState.done(
          ok: false,
          message: aiFailureText(failure.message),
        ),
      );
      return null;
    }
  }

  /// 把选择（null = 主机默认）连同那家的能力快照写回草稿。主机默认在清单里找不到时
  /// 快照按最保守的取（不发工具、不附图），请求时主机会给出明确错误。
  void _applyRelayChoice(
    String draftId,
    String? providerId,
    AiRelayProviderList list,
  ) {
    final int index = _drafts.indexWhere(
      (_AiProviderDraft d) => d.id == draftId,
    );
    if (index < 0) return;
    final _AiProviderDraft draft = _drafts[index];
    final AiRelayProviderInfo? info = list.byId(
      providerId ?? list.defaultProviderId,
    );
    final _AiProviderDraft next = draft.copyWith(
      relay: AiRelayTarget(hostId: draft.relay!.hostId, providerId: providerId),
      model: info?.model ?? '',
      toolCallingOverride: (info?.supportsTools ?? false)
          ? AiToolCallingOverride.forceOn
          : AiToolCallingOverride.forceOff,
      acceptsImages: info?.acceptsImages ?? false,
    );
    final AiProviderConfig? before = draft.toConfig();
    final AiProviderConfig? after = next.toConfig();
    if (before != null &&
        after != null &&
        _encodeConfig(before) == _encodeConfig(after)) {
      return;
    }
    _update(index, next);
  }

  /// 「主机上的提供商」：现拉主机清单，弹一列可选项（主机默认 + 每一家）。
  Future<void> _pickRelayProvider(BuildContext anchor, String draftId) async {
    final AiRelayProviderList? list = await _loadRelayProviders(draftId);
    final _AiProviderDraft? draft = _draftById(draftId);
    if (list == null || draft == null || !mounted || !anchor.mounted) return;
    if (list.providers.isEmpty) {
      setState(
        () => _probes[draftId] = _ProbeState.done(
          ok: false,
          message: t.ai_relay_host_providers_empty(host: draft.displayName),
        ),
      );
      return;
    }
    final String? defaultName = list.byId(list.defaultProviderId)?.name;
    final (String?,)? picked = await showAppDialog<(String?,)>(
      context: anchor,
      builder: (BuildContext dialogContext) => FushiDialogFrame(
        maxWidth: 480,
        scrollable: false,
        child: FushiModalSheetFrame(
          title: t.ai_relay_host_provider_pick(host: draft.displayName),
          leadingIcon: FushiIcons.server,
          scrollable: true,
          bodyPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          body: FushiGroupedList(
            key: const ValueKey<String>('ai-relay-provider-picker'),
            children: <Widget>[
              if (defaultName != null)
                FushiListItem(
                  key: const ValueKey<String>('ai-relay-provider-default'),
                  leading: const FushiListLeadingIcon(
                    FushiIcons.ai,
                    tone: FushiCardTone.tertiary,
                  ),
                  title: Text(t.ai_relay_host_default_with(name: defaultName)),
                  onTap: () => Navigator.of(dialogContext).pop((null,)),
                ),
              for (final AiRelayProviderInfo info in list.providers)
                FushiListItem(
                  key: ValueKey<String>('ai-relay-provider-${info.id}'),
                  leading: const FushiListLeadingIcon(
                    FushiIcons.cloud,
                    tone: FushiCardTone.secondary,
                  ),
                  title: Text(info.name),
                  subtitle: info.model.isEmpty
                      ? null
                      : Text(info.model, overflow: TextOverflow.ellipsis),
                  onTap: () => Navigator.of(dialogContext).pop((info.id,)),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    _applyRelayChoice(draftId, picked.$1, list);
  }

  /// 「添加提供商 › 互联主机」：探测开放了 AI 转发的已配对主机，选一台，建一条指向
  /// 它默认提供商的条目，进编辑页并现拉它的提供商清单（能力快照随之刷新）。
  Future<void> _addInterconnectHost() async {
    final AppModel? appModel = _appModel;
    if (appModel == null) return;
    final Future<List<InterconnectHostTarget>> hosts =
        widget.relayHostProbe?.call() ??
        probeAiRelayHostTargets(SyncRepository(appModel.database));
    final InterconnectHostTarget? host =
        await showAppDialog<InterconnectHostTarget>(
          context: context,
          builder: (BuildContext dialogContext) => FushiDialogFrame(
            maxWidth: 480,
            scrollable: false,
            child: FushiModalSheetFrame(
              title: t.ai_relay_hosts_title,
              leadingIcon: FushiIcons.server,
              scrollable: true,
              bodyPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              body: FutureBuilder<List<InterconnectHostTarget>>(
                future: hosts,
                builder:
                    (
                      BuildContext context,
                      AsyncSnapshot<List<InterconnectHostTarget>> snapshot,
                    ) => _relayHostList(dialogContext, snapshot),
              ),
            ),
          ),
        );
    if (host == null || !mounted) return;
    final String id = 'ai-${DateTime.now().microsecondsSinceEpoch}';
    setState(() {
      _drafts.add(_AiProviderDraft.interconnectHost(host, id: id));
    });
    unawaited(_saveValidDrafts());
    unawaited(_openEditor(id));
    unawaited(_loadRelayProviders(id));
  }

  /// 选主机弹窗的正文：探测中 / 一台都没有（说清楚要检查什么）/ 主机列表。
  Widget _relayHostList(
    BuildContext dialogContext,
    AsyncSnapshot<List<InterconnectHostTarget>> snapshot,
  ) {
    if (snapshot.connectionState != ConnectionState.done) {
      return Padding(
        key: const ValueKey<String>('ai-relay-hosts-searching'),
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Row(
          children: <Widget>[
            const SizedBox.square(
              dimension: 18,
              child: FushiCircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Expanded(child: Text(t.ai_relay_hosts_searching)),
          ],
        ),
      );
    }
    final List<InterconnectHostTarget> found =
        snapshot.data ?? const <InterconnectHostTarget>[];
    if (found.isEmpty) {
      return FushiInlineNotice(
        key: const ValueKey<String>('ai-relay-hosts-empty'),
        severity: FushiNoticeSeverity.info,
        message: t.ai_relay_hosts_empty,
      );
    }
    return FushiGroupedList(
      key: const ValueKey<String>('ai-relay-host-picker'),
      children: <Widget>[
        for (final InterconnectHostTarget target in found)
          FushiListItem(
            key: ValueKey<String>('ai-relay-host-${target.hostId}'),
            leading: const FushiListLeadingIcon(
              FushiIcons.server,
              tone: FushiCardTone.tertiary,
            ),
            title: Text(target.displayName),
            onTap: () => Navigator.of(dialogContext).pop(target),
          ),
      ],
    );
  }

  /// 第 [pos] 把 API Key 的输入框：框下是「末尾四位 · 状态」，框尾是启用开关与删除。
  ///
  /// 第一把沿用单 key 时代的 `ai-provider-<i>-api-key` 键（既有测试与焦点驱动脚本
  /// 按它找），其余按位置编号。
  Widget _apiKeyField(
    BuildContext context,
    int index,
    _AiProviderDraft draft,
    int pos,
  ) {
    final _AiKeyDraft key = draft.apiKeys[pos];
    final bool several = draft.apiKeys.length > 1;
    void replace(_AiKeyDraft? next) {
      final List<_AiKeyDraft> keys = <_AiKeyDraft>[...draft.apiKeys];
      if (next == null) {
        keys.removeAt(pos);
      } else {
        keys[pos] = next;
      }
      // 列表至少留一个输入框：删掉最后一把等于把它清空。
      _update(
        index,
        draft.copyWith(
          apiKeys: keys.isEmpty ? <_AiKeyDraft>[_AiKeyDraft.empty()] : keys,
        ),
      );
    }

    final bool hasValue = key.value.trim().isNotEmpty;
    return _textField(
      key: ValueKey<String>(
        pos == 0
            ? 'ai-provider-$index-api-key'
            : 'ai-provider-$index-api-key-$pos',
      ),
      label: several
          ? t.ai_provider_api_key_numbered(n: pos + 1)
          : t.ai_provider_api_key,
      initialValue: key.value,
      obscureText: true,
      helperText: hasValue ? _apiKeyStatus(context, draft.id, key) : null,
      onChanged: (String value) => replace(key.copyWith(value: value)),
      suffixIcon: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (several || hasValue)
            FushiIconButtonControl(
              key: ValueKey<String>('ai-provider-$index-api-key-$pos-toggle'),
              tooltip: key.enabled
                  ? t.ai_provider_api_key_disable
                  : t.ai_provider_api_key_enable,
              isSelected: key.enabled,
              icon: FushiIcon(
                key.enabled ? FushiIcons.check : FushiIcons.block,
              ),
              onPressed: () => replace(key.copyWith(enabled: !key.enabled)),
            ),
          if (several || hasValue)
            FushiIconButtonControl(
              key: ValueKey<String>('ai-provider-$index-api-key-$pos-remove'),
              tooltip: t.ai_provider_api_key_remove,
              icon: const FushiIcon(FushiIcons.delete),
              onPressed: () => replace(null),
            ),
        ],
      ),
    );
  }

  /// 「末尾 abcd · 正常 / 已停用 / 冷却中到几点（原因）」。冷却记录只由调用层写，
  /// 这里只读全局装配点（[aiKeyHealthStore]）；探测结束时 setState 会刷新它。
  String _apiKeyStatus(
    BuildContext context,
    String providerId,
    _AiKeyDraft key,
  ) {
    final String tail = AiApiKey(key.value).tail;
    if (!key.enabled) return t.ai_provider_api_key_disabled(tail: tail);
    final AiKeyHealth? health = aiKeyHealthStore.read(
      aiKeyFingerprint(providerId, key.value),
    );
    final DateTime now = DateTime.now();
    if (health == null || !health.isCoolingAt(now)) {
      return t.ai_provider_api_key_ok(tail: tail);
    }
    final DateTime until = health.cooldownUntil.toLocal();
    final MaterialLocalizations l10n = MaterialLocalizations.of(context);
    final String clock = l10n.formatTimeOfDay(TimeOfDay.fromDateTime(until));
    final bool sameDay =
        until.year == now.year &&
        until.month == now.month &&
        until.day == now.day;
    return t.ai_provider_api_key_cooling(
      tail: tail,
      time: sameDay ? clock : '${l10n.formatShortMonthDay(until)} $clock',
      reason: aiFailureText(health.reason),
    );
  }

  /// 编辑页的输入框：MD3 填充式 / Apple 实色字段（[FushiTextFormFieldControl]），
  /// 错误与说明在框下。
  Widget _textField({
    required Key key,
    required String label,
    required ValueChanged<String> onChanged,
    String? initialValue,
    TextEditingController? controller,
    String? hintText,
    String? helperText,
    String? errorText,
    bool obscureText = false,
    TextInputType? keyboardType,
    Widget? suffixIcon,
  }) {
    return FushiTextFormFieldControl(
      key: key,
      initialValue: initialValue,
      controller: controller,
      obscureText: obscureText,
      // 密钥：关掉输入建议与自动纠错（与 SettingsFormField 同口径）。
      enableSuggestions: !obscureText,
      autocorrect: !obscureText,
      keyboardType: keyboardType,
      decoration: InputDecoration(
        labelText: label,
        hintText: hintText,
        helperText: helperText,
        errorText: errorText,
        errorMaxLines: 3,
        suffixIcon: suffixIcon,
        border: const OutlineInputBorder(),
      ),
      onChanged: onChanged,
    );
  }

  /// 「模型」字段的 controller（key = draft.id），随条目删除一起销毁。
  TextEditingController _modelController(_AiProviderDraft draft) =>
      _modelControllers.putIfAbsent(
        draft.id,
        () => TextEditingController(text: draft.model),
      );

  /// 「价格」某个字段的 controller；首次 build 时按草稿值建。
  TextEditingController _pricingController(
    String draftId,
    String field,
    String text,
  ) => _pricingControllers
      .putIfAbsent(draftId, () => <String, TextEditingController>{})
      .putIfAbsent(field, () => TextEditingController(text: text));

  /// 把已建的单价输入框对齐到 [pricing]（还没建的首次 build 时自然按草稿建）。
  void _syncPricingControllers(String draftId, AiModelPricing pricing) {
    final Map<String, TextEditingController>? fields =
        _pricingControllers[draftId];
    if (fields == null) return;
    for (final MapEntry<String, String> entry in _pricingTexts(
      pricing,
    ).entries) {
      final TextEditingController? controller = fields[entry.key];
      if (controller != null && controller.text != entry.value) {
        controller.text = entry.value;
      }
    }
  }

  void _disposePricingControllers(String draftId) {
    final Map<String, TextEditingController>? fields = _pricingControllers
        .remove(draftId);
    if (fields == null) return;
    for (final TextEditingController controller in fields.values) {
      controller.dispose();
    }
  }

  /// 贴在「模型」字段尾部的候选选择器。
  ///
  /// BUG-2618：此前候选是字段**外面**另起的一行下拉，于是同一个值有了两个输入
  /// 控件——选完下拉，上面的输入框不跟着变（它吃 `initialValue`，只认第一次
  /// build），界面当场自相矛盾，而真正落盘的偏偏是用户没在看的那一个；那行下拉
  /// 还只在拉过一次之后才凭空出现，把字段间距顶开，标签又和下方按钮同名
  /// （「获取模型列表」）。一个值只留一个输入控件，候选从字段自己身上出。
  Widget _modelPickerButton(int index, _AiProviderDraft draft) {
    final bool busy = _probes[draft.id]?.running ?? false;
    // 地址还没填成合法 URL 时拉不了候选，直接置灰，而不是点了再报通用错误。
    final bool ready = draft.toConfig() != null;
    // 还没拉过候选时点按先走网络，此刻没有菜单可按住展开。
    final bool fetched = _models[draft.id]?.isNotEmpty ?? false;
    return Builder(
      builder: (BuildContext anchor) {
        final VoidCallback? pick = ready && !busy
            ? () => unawaited(_pickModel(anchor, draft.id))
            : null;
        return FushiMenuPressHold(
          onOpen: fetched ? pick : null,
          child: FushiIconButtonControl(
            key: ValueKey<String>('ai-provider-$index-model-picker'),
            tooltip: t.ai_provider_model_pick,
            icon: busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: FushiCircularProgressIndicator(strokeWidth: 2),
                  )
                : const FushiIcon(FushiIcons.dropDown),
            onPressed: pick,
          ),
        );
      },
    );
  }

  /// 弹出候选，把选中的模型写回「模型」字段，并带入上游给的收图能力与单价。
  ///
  /// 候选显示上游的模型名（[AiUpstreamModel.label]），存的仍是 id。收图开关与单价
  /// 描述的是**模型**而不是提供商：换了模型，旧值就是上一个模型的，所以上游给了
  /// 哪项就用哪项覆盖（单价整组换，含币种 USD，没给的缓存价清空而不是留旧模型的）；
  /// 上游没给的项（OpenAI 官方不回单价、Gemini 不回收图能力）保持用户原值。
  ///
  /// 还没拉过就先拉一次：用户点这个箭头的意思就是「给我看有哪些模型」，再要求他
  /// 先去点一次下面的按钮没有任何信息增量。
  Future<void> _pickModel(BuildContext anchor, String draftId) async {
    int at = _drafts.indexWhere((_AiProviderDraft d) => d.id == draftId);
    if (at < 0) return;
    if ((_models[draftId] ?? const <AiUpstreamModel>[]).isEmpty) {
      await _fetchModels(_drafts[at]);
      if (!mounted) return;
    }
    final List<AiUpstreamModel> fetched =
        _models[draftId] ?? const <AiUpstreamModel>[];
    // 拉失败或一条都没有：原因已经在探测结果那行文案里，不再弹一个空菜单。
    if (fetched.isEmpty || !anchor.mounted) return;
    at = _drafts.indexWhere((_AiProviderDraft d) => d.id == draftId);
    if (at < 0) return;
    final String current = _drafts[at].model;
    AiUpstreamModel? selected;
    for (final AiUpstreamModel model in fetched) {
      if (model.id == current) selected = model;
    }
    final AiUpstreamModel? picked = await showFushiMenu<AiUpstreamModel>(
      context: anchor,
      positionBuilder: fushiMenuAnchorPosition(anchor),
      // 按钮只有一个图标宽，菜单不跟着缩成一条——模型名普遍很长（OpenRouter 的
      // 还带组织前缀）。
      constraints: const BoxConstraints(minWidth: 240),
      initialValue: selected,
      items: <PopupMenuEntry<AiUpstreamModel>>[
        for (final AiUpstreamModel model in fetched)
          PopupMenuItem<AiUpstreamModel>(
            value: model,
            child: _modelMenuLabel(anchor, model),
          ),
      ],
    );
    if (picked == null || !mounted) return;
    final int now = _drafts.indexWhere((_AiProviderDraft d) => d.id == draftId);
    if (now < 0) return;
    final _AiProviderDraft before = _drafts[now];
    final _AiProviderDraft next = before.copyWith(
      model: picked.id,
      acceptsImages: picked.acceptsImages ?? before.acceptsImages,
      pricing: picked.pricing ?? before.pricing,
    );
    // 字段吃的就是这些 controller，写它即所见；草稿同步推进，两者不存在中间态。
    _modelController(next).text = next.model;
    _syncPricingControllers(next.id, next.pricing);
    _update(now, next);
  }

  /// 候选一行：上游给了显示名就显示名在上、id 在下（存的是 id，用户要能对上）。
  Widget _modelMenuLabel(BuildContext context, AiUpstreamModel model) {
    final String? name = model.displayName;
    if (name == null) {
      return Text(model.id, overflow: TextOverflow.ellipsis);
    }
    final ThemeData theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(name, overflow: TextOverflow.ellipsis),
        Text(
          model.id,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 功能 → 提供商
  // ---------------------------------------------------------------------------

  /// 只有「配全了」的提供商才进选项：让用户把功能指到一家没填 key 的提供商上，
  /// 等于把失败推迟到功能真跑的时候，那时既没有上下文也没有配置入口。
  List<AiProviderConfig> _usableProviders() => <AiProviderConfig>[
    for (final _AiProviderDraft draft in _drafts)
      if (draft.toConfig() case final AiProviderConfig config)
        if (config.isUsable) config,
  ];

  /// 默认提供商：没单独指派的功能都用它，配一家只要选这一次。
  Widget _defaultProviderRow() {
    final List<AiProviderConfig> usable = _usableProviders();
    final String? assigned = _assignments.defaultProviderId;
    // 指向已删除/已失效的那家时回落到「未指定」，否则当前值会落在选项之外。
    final String? current = usable.any((AiProviderConfig c) => c.id == assigned)
        ? assigned
        : null;
    return _assignmentRow(
      key: const ValueKey<String>('ai-feature-default'),
      menuKey: const ValueKey<String>('ai-feature-default-provider'),
      icon: FushiIcons.ai,
      title: t.ai_feature_default_provider,
      summary: t.ai_feature_default_provider_summary,
      current: current,
      options: <(String?, String)>[
        (null, t.ai_feature_unset),
        for (final AiProviderConfig config in usable)
          (config.id, config.displayName),
      ],
      onChanged: _setDefault,
    );
  }

  Widget _featureRow(AiFeature feature) {
    // 云端语音转录要上传音频到转录端点，互联主机提供商只转发对话补全，不列。
    final List<AiProviderConfig> usable = <AiProviderConfig>[
      for (final AiProviderConfig c in _usableProviders())
        if (feature != AiFeature.cloudTranscription || !c.isInterconnectHost) c,
    ];
    final String? assigned = _assignments.providerIdFor(feature);
    // 显式指派的那家没配全 / 已停用 / 根本不在清单里：运行时 resolve 一律回 null、
    // 不退回默认，所以这里也不能把它显示成「跟随默认」——那等于告诉用户能用，实际
    // 点下去提示没配 AI。「不在清单里」不止删除一条来路（删除时 withoutProvider
    // 已清映射）：备份恢复、旧版本写入、提供商条目解码失败被逐条丢弃都会留下它。
    final bool assignedUnavailable =
        assigned != null &&
        assigned != kAiFeatureDisabled &&
        !usable.any((AiProviderConfig c) => c.id == assigned);
    // 显式指派的每一种取值（可用的那家 / 关掉 / 不可用）在选项里都有对应项，
    // 所以当前值就是指派本身；只有「没显式指派」才落到「跟随默认」那一项。
    final String? current = assigned;
    final String? defaultName = usable
        .where((AiProviderConfig c) => c.id == _assignments.defaultProviderId)
        .map((AiProviderConfig c) => c.displayName)
        .firstOrNull;

    final Widget row = _assignmentRow(
      key: ValueKey<String>('ai-feature-${feature.storageKey}'),
      menuKey: ValueKey<String>('ai-feature-${feature.storageKey}-provider'),
      icon: _featureIcon(feature),
      title: _featureTitle(feature),
      summary: _featureSummary(feature),
      current: current,
      // 不跟随默认的功能（云端语音转录）：「未指定」就是不用，不再列「跟随默认」
      // 与等价的「不使用 AI」两项。
      options: <(String?, String)>[
        (
          null,
          defaultName == null || !feature.followsDefaultProvider
              ? t.ai_feature_unset
              : t.ai_feature_follow_default(name: defaultName),
        ),
        for (final AiProviderConfig config in usable)
          (config.id, config.displayName),
        if (assignedUnavailable) (assigned, t.ai_feature_assigned_unavailable),
        if (feature.followsDefaultProvider)
          (kAiFeatureDisabled, t.ai_feature_disabled),
      ],
      onChanged: (String? value) => _setAssignment(feature, value),
    );
    // 单独指定过（含「不使用 AI」与指向失效的那家）= 改过默认值：行首圆点标记，
    // 行尾「恢复默认」清掉显式指派、回到跟随默认提供商。
    return SettingsModifiedRow(
      key: ValueKey<String>('ai-feature-${feature.storageKey}-modified'),
      modified: assigned != null,
      onReset: () => _setAssignment(feature, null),
      child: row,
    );
  }

  /// 「功能 → 提供商」的一条设置选择行：标题 + 说明，行尾是当前值 + 弹出菜单
  /// （MD3 菜单 / Apple 弹出按钮，当前项打勾）。
  Widget _assignmentRow({
    required Key key,
    required Key menuKey,
    required IconData icon,
    required String title,
    required String summary,
    required String? current,
    required List<(String?, String)> options,
    required ValueChanged<String?> onChanged,
  }) {
    final int selected = options.indexWhere(
      ((String?, String) option) => option.$1 == current,
    );
    return KeyedSubtree(
      key: key,
      child: AdaptiveSettingsRow(
        icon: icon,
        showIcon: true,
        title: title,
        subtitle: summary,
        // 按钮的真实最大宽（见 [_aiChoiceMaxWidth]）。不声明的话堆叠判据套 220 的
        // 经验值，手机宽度（~360）仍走行内布局，标题与说明被挤到十几 dp、一字一行。
        // 声明后窄行把按钮落到标题下一行。
        trailingWidth: _aiChoiceMaxWidth(context),
        trailing: _AiChoiceButton(
          key: menuKey,
          semanticLabel: title,
          labels: <String>[
            for (final (String?, String) option in options) option.$2,
          ],
          selectedIndex: selected < 0 ? null : selected,
          onChanged: (int index) => onChanged(options[index].$1),
        ),
      ),
    );
  }

  /// 功能行的单色图标（只做辨识，不上彩色底块）。
  static IconData _featureIcon(AiFeature feature) => switch (feature) {
    AiFeature.galgameTextProcess => FushiIcons.game,
    AiFeature.dictStyle => FushiIcons.ankiCard,
    AiFeature.lapisStyle => FushiIcons.dashboardCustomize,
    AiFeature.srsTemplate => FushiIcons.textFields,
    AiFeature.srsNoteField => FushiIcons.edit,
    AiFeature.videoIdentify => FushiIcons.video,
    AiFeature.videoSearch => FushiIcons.subtitles,
    AiFeature.customTheme => FushiIcons.appearance,
    AiFeature.acquire => FushiIcons.download,
    AiFeature.mangaOcr => FushiIcons.ocr,
    AiFeature.audiobookCast => FushiIcons.voice,
    AiFeature.mangaAudio => FushiIcons.voice,
    AiFeature.collectionOrder => FushiIcons.sort,
    AiFeature.libraryOrganize => FushiIcons.aiAssistant,
    AiFeature.subtitleProofread => FushiIcons.edit,
    AiFeature.cloudTranscription => FushiIcons.subtitles,
    AiFeature.mediaLinks => FushiIcons.aiAssistant,
    AiFeature.musicVisualizerTheme => FushiIcons.animation,
    AiFeature.agent => FushiIcons.aiAssistant,
  };

  // ---------------------------------------------------------------------------
  // 变更与落盘
  // ---------------------------------------------------------------------------

  void _update(int index, _AiProviderDraft next) {
    setState(() {
      _drafts[index] = next;
      // 配置变了，上一次自检结论作废——留着会让用户照着一条针对旧地址的
      // 「连接成功」去排查新地址的问题。
      _probes.remove(next.id);
      // 模型候选同理，而且更隐蔽：箭头的语义是「没缓存才去拉」，不清的话用户改完
      // baseUrl / apiKey / 协议再点箭头，拿到的是**旧端点**的清单且永远不会自愈。
      _models.remove(next.id);
    });
    _saveDebounce?.cancel();
    _saveDebounce = Timer(_kSaveDebounce, () => unawaited(_saveValidDrafts()));
  }

  void _delete(int index) {
    final String id = _drafts[index].id;
    setState(() {
      _probes.remove(id);
      _models.remove(id);
      _modelControllers.remove(id)?.dispose();
      _disposePricingControllers(id);
      _drafts.removeAt(index);
    });
    unawaited(_saveValidDrafts());
    // 删一家提供商必须同步清理指向它的功能映射，否则映射悬空。
    unawaited(
      _persistAssignments(
        (AiFeatureAssignments current) => current.withoutProvider(id),
      ),
    );
  }

  void _setAssignment(AiFeature feature, String? providerId) {
    unawaited(
      _persistAssignments(
        (AiFeatureAssignments current) =>
            current.withAssignment(feature, providerId),
      ),
    );
  }

  void _setDefault(String? providerId) {
    unawaited(
      _persistAssignments(
        (AiFeatureAssignments current) => current.withDefault(providerId),
      ),
    );
  }

  /// 指派的改动总是作用在**落盘真值**上（读-改-写），不拿页面里的旧快照覆盖。
  Future<void> _persistAssignments(
    AiFeatureAssignments Function(AiFeatureAssignments current) change,
  ) async {
    final AppModel? appModel = _appModel;
    if (appModel == null) return;
    await appModel.prefsRepo.setAiFeatureAssignments(
      change(appModel.prefsRepo.storedAiFeatureAssignments),
    );
    if (mounted) setState(() {});
  }

  /// 按草稿列表落盘；**只有显式删除（[_delete]）能让一家提供商从磁盘消失**。
  ///
  /// 无效草稿（地址改到一半、关掉明文 HTTP 放行）是用户正在编辑的中间态：它留在
  /// UI 里，磁盘上则保留这一 id **上一次落盘的有效版本**。此前直接跳过它——整份
  /// 覆盖的写法于是把这家从磁盘删掉，指向它的功能映射当场悬空，用户此时离开页面
  /// 就永久丢了这家的 key 与模型。从没有效过的新草稿磁盘上本来就没有，照旧不写。
  ///
  /// 保留的旧版本一律**停用**落盘：用户正在改它，旧配置不该在后台继续被调用——
  /// 尤其草稿是在收紧（关掉明文 HTTP、停用这家）时，照原样保留旧版等于把用户
  /// 刚撤回的放行悄悄留着。草稿重新有效时按草稿自己的启用状态写回。
  Future<void> _saveValidDrafts() async {
    // 用 build 期抓住的引用，不用 ref——本方法也从 dispose 里调（见 [_appModel]）。
    final AppModel? appModel = _appModel;
    if (appModel == null) return;
    // 以磁盘当前清单为底按条合并：只有本页改过的草稿才写；没改过的保留磁盘版本
    // （可能刚被 `fushi_cli` 改过）；别处新增的保留；只有本页显式删掉的（基线里
    // 有、草稿里没有）才从磁盘去掉。
    final Map<String, _AiProviderDraft> drafts = <String, _AiProviderDraft>{
      for (final _AiProviderDraft draft in _drafts) draft.id: draft,
    };
    final Set<String> written = <String>{};
    final List<AiProviderConfig> configs = <AiProviderConfig>[];
    for (final AiProviderConfig persisted in appModel.prefsRepo.aiProviders) {
      final _AiProviderDraft? draft = drafts[persisted.id];
      if (draft == null) {
        if (!_baseline.containsKey(persisted.id)) configs.add(persisted);
        continue;
      }
      written.add(persisted.id);
      configs.add(
        _draftDirty(draft)
            ? (draft.toConfig() ?? persisted.copyWith(enabled: false))
            : persisted,
      );
    }
    for (final _AiProviderDraft draft in _drafts) {
      if (written.contains(draft.id)) continue;
      final AiProviderConfig? config = draft.toConfig();
      if (config != null) configs.add(config);
    }
    // 先推进基线再写：写入会同步通知 [_onPrefsChanged]，那时基线已是新值。
    _baseline = <String, String>{
      for (final AiProviderConfig config in configs)
        config.id: _encodeConfig(config),
    };
    await appModel.prefsRepo.setAiProviders(configs);
  }

  /// 「添加提供商」：先选一个内置预设（含「自定义」），再按预设建条目。
  Future<void> _pickPresetAndAdd() async {
    final AiProviderPreset? preset = await showAppDialog<AiProviderPreset>(
      context: context,
      // 共享弹窗骨架（标题行 + 可滚动正文），预设是一列标准列表行：图标区分
      // 本地 / 云端，副标题是默认地址。
      builder: (BuildContext dialogContext) => FushiDialogFrame(
        maxWidth: 480,
        scrollable: false,
        child: FushiModalSheetFrame(
          title: t.ai_provider_add,
          leadingIcon: FushiIcons.add,
          scrollable: true,
          bodyPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          // M3E 分段卡片列表（首尾大圆角、行间 2）+ 形状底行首图标。
          body: FushiGroupedList(
            key: const ValueKey<String>('ai-provider-preset-picker'),
            children: <Widget>[
              // 互联主机：用已配对设备上配的 AI，key 留在那台设备（反馈 M8KvhMTHVS）。
              FushiListItem(
                key: const ValueKey<String>(
                  'ai-provider-preset-$kAiInterconnectPresetId',
                ),
                leading: const FushiListLeadingIcon(
                  FushiIcons.server,
                  tone: FushiCardTone.tertiary,
                ),
                title: Text(t.ai_provider_preset_interconnect),
                subtitle: Text(t.ai_provider_preset_interconnect_summary),
                onTap: () =>
                    Navigator.of(dialogContext).pop(_kInterconnectPickerEntry),
              ),
              for (final AiProviderPreset preset in kAiProviderPresets)
                FushiListItem(
                  key: ValueKey<String>('ai-provider-preset-${preset.id}'),
                  leading: FushiListLeadingIcon(
                    preset.isLocal ? FushiIcons.devices : FushiIcons.cloud,
                    tone: preset.isLocal
                        ? FushiCardTone.tertiary
                        : FushiCardTone.secondary,
                  ),
                  title: Text(preset.displayName),
                  subtitle: preset.baseUrl.isEmpty
                      ? null
                      : Text(preset.baseUrl, overflow: TextOverflow.ellipsis),
                  onTap: () => Navigator.of(dialogContext).pop(preset),
                ),
            ],
          ),
        ),
      ),
    );
    if (preset == null || !mounted) return;
    if (identical(preset, _kInterconnectPickerEntry)) {
      await _addInterconnectHost();
      return;
    }
    final String id = 'ai-${DateTime.now().microsecondsSinceEpoch}';
    setState(() {
      _drafts.add(_AiProviderDraft.fromPreset(preset, id: id));
    });
    unawaited(_saveValidDrafts());
    // 新加的一家直接进编辑页：接下来要做的就是填密钥 / 模型。
    unawaited(_openEditor(id));
  }

  // ---------------------------------------------------------------------------
  // 出站探测
  // ---------------------------------------------------------------------------

  /// 拉模型列表。
  ///
  /// 存在的理由：预设里的默认模型名**必然过时**（厂商迭代比本 app 发版快），把用户
  /// 钉死在写死的字符串上迟早变成「开箱即 404」。
  Future<void> _fetchModels(_AiProviderDraft draft) =>
      _probe(draft, collectModels: true);

  /// 测试连接：对所配模型发一次最小 chat 请求（[AiChatClient.ping]），验证的是
  /// 功能真正要走的 chat 端点 + 鉴权 + 模型名。
  ///
  /// 多把 key 时 ping 逐把真打（冷却中的也打）：用户充值 / 换权限后点一下，通过
  /// 的那把冷却随即清掉，框下状态（[_apiKeyStatus]）在探测结束的 setState 里刷新，
  /// 不必等冷却自然到期，也不需要单独的「重置冷却」按钮。
  ///
  /// 还没填模型时无从 chat，退回 listModels——它至少能验地址与鉴权，而「模型」
  /// 字段的提示本来就是「可留空，再拉取列表」；此时卡片状态标仍是「未配置完整」，
  /// 不会让人误以为这家已经能用。
  Future<void> _testConnection(_AiProviderDraft draft) =>
      _probe(draft, collectModels: false);

  Future<void> _probe(
    _AiProviderDraft draft, {
    required bool collectModels,
  }) async {
    final AiProviderConfig? config = draft.toConfig();
    if (config == null) return;
    setState(() => _probes[draft.id] = const _ProbeState.running());
    // 必须走统一出站装配点：[AiChatClient] 默认即 `createAppHttpIoClient()`。
    // 裸 `http.Client()` 既绕过应用代理与连接超时（用户在代理环境下会遇到
    // 「浏览正常、点测试连接却失败」这种自相矛盾的结果），也会被
    // `test/tools/outbound_http_discipline_guard_test.dart` 判红。
    final AiChatClient client =
        widget.clientFactory?.call() ??
        AiChatClient.unbound(relayTransport: widget.relayTransport);
    _ProbeState result;
    List<AiUpstreamModel>? models;
    try {
      if (collectModels) {
        final List<AiUpstreamModel> fetched = await client.listModels(config);
        models = fetched;
        result = _ProbeState.done(
          ok: true,
          message: t.ai_provider_models_fetched(count: fetched.length),
        );
      } else {
        // 互联主机提供商的模型在主机上：一律让主机对所选那家真发一次（ping）。
        if (config.model.trim().isEmpty && !config.isInterconnectHost) {
          await client.listModels(config);
        } else {
          await client.ping(config);
        }
        result = _ProbeState.done(ok: true, message: t.ai_provider_test_ok);
      }
    } on AiChatFailure catch (failure) {
      // failure.message 已经是脱敏短码（绝不含 key / 完整 URL / 响应体原文）。
      result = _ProbeState.done(
        ok: false,
        message: t.ai_provider_test_failed(
          reason: aiFailureText(failure.message),
        ),
      );
    } finally {
      client.close();
    }
    if (!mounted) return;
    setState(() {
      _probes[draft.id] = result;
      if (models != null) _models[draft.id] = models;
    });
  }

  // ---------------------------------------------------------------------------
  // 文案
  // ---------------------------------------------------------------------------

  String _featureTitle(AiFeature feature) => switch (feature) {
    AiFeature.galgameTextProcess => t.ai_feature_galgame_text_process,
    AiFeature.dictStyle => t.ai_feature_dict_style,
    AiFeature.lapisStyle => t.ai_feature_lapis_style,
    AiFeature.srsTemplate => t.ai_feature_srs_template,
    AiFeature.srsNoteField => t.ai_feature_srs_note_field,
    AiFeature.videoIdentify => t.ai_feature_video_identify,
    AiFeature.videoSearch => t.ai_feature_video_search,
    AiFeature.customTheme => t.ai_feature_custom_theme,
    AiFeature.acquire => t.ai_feature_acquire,
    AiFeature.mangaOcr => t.ai_feature_manga_ocr,
    AiFeature.audiobookCast => t.ai_feature_audiobook_cast,
    AiFeature.mangaAudio => t.ai_feature_manga_audio,
    AiFeature.collectionOrder => t.ai_feature_collection_order,
    AiFeature.libraryOrganize => t.ai_feature_library_organize,
    AiFeature.subtitleProofread => t.ai_feature_subtitle_proofread,
    AiFeature.cloudTranscription => t.ai_feature_cloud_transcription,
    AiFeature.mediaLinks => t.ai_feature_media_links,
    AiFeature.musicVisualizerTheme => t.ai_feature_music_visualizer_theme,
    AiFeature.agent => t.ai_feature_agent,
  };

  String _featureSummary(AiFeature feature) => switch (feature) {
    AiFeature.galgameTextProcess => t.ai_feature_galgame_text_process_summary,
    AiFeature.dictStyle => t.ai_feature_dict_style_summary,
    AiFeature.lapisStyle => t.ai_feature_lapis_style_summary,
    AiFeature.srsTemplate => t.ai_feature_srs_template_summary,
    AiFeature.srsNoteField => t.ai_feature_srs_note_field_summary,
    AiFeature.videoIdentify => t.ai_feature_video_identify_assist_summary,
    AiFeature.videoSearch => t.ai_feature_video_search_subtitle_summary,
    AiFeature.customTheme => t.ai_feature_custom_theme_summary,
    AiFeature.acquire => t.ai_feature_acquire_summary,
    AiFeature.mangaOcr => t.ai_feature_manga_ocr_summary,
    AiFeature.audiobookCast => t.ai_feature_audiobook_cast_summary,
    AiFeature.mangaAudio => t.ai_feature_manga_audio_summary,
    AiFeature.collectionOrder => t.ai_feature_collection_order_summary,
    AiFeature.libraryOrganize => t.ai_feature_library_organize_summary,
    AiFeature.subtitleProofread => t.ai_feature_subtitle_proofread_summary,
    AiFeature.cloudTranscription => t.ai_feature_cloud_transcription_summary,
    AiFeature.mediaLinks => t.ai_feature_media_links_summary,
    AiFeature.musicVisualizerTheme =>
      t.ai_feature_music_visualizer_theme_summary,
    AiFeature.agent => t.ai_feature_agent_summary,
  };

  /// 推理：先选「默认」（不发字段）还是「自定义」，自定义时下面多一条强度滑条。
  /// 「默认」不是强弱里的一档，不放进滑条。能选的强弱不足两档时没有滑条可调，
  /// 整行是普通选项。
  List<Widget> _reasoningRows(
    int index,
    _AiProviderDraft draft,
    List<AiReasoningEffort> choices,
  ) {
    // 存着的档位这家不生效时按「默认」显示（实际就是不发）。
    final AiReasoningEffort current = choices.contains(draft.reasoningEffort)
        ? draft.reasoningEffort
        : AiReasoningEffort.none;
    void choose(AiReasoningEffort effort) {
      if (effort != current) {
        _update(index, draft.copyWith(reasoningEffort: effort));
      }
    }

    // 从弱到强（枚举声明顺序）。
    final List<AiReasoningEffort> levels = <AiReasoningEffort>[
      for (final AiReasoningEffort effort in choices)
        if (effort != AiReasoningEffort.none) effort,
    ];
    final Key key = ValueKey<String>('ai-provider-$index-reasoning');
    if (levels.length < 2) {
      return <Widget>[
        KeyedSubtree(
          key: key,
          child: AdaptiveSettingsRow(
            title: t.ai_provider_reasoning,
            trailing: _AiChoiceButton(
              semanticLabel: t.ai_provider_reasoning,
              labels: choices.map(_reasoningLabel).toList(),
              selectedIndex: choices.indexOf(current),
              onChanged: (int value) => choose(choices[value]),
            ),
          ),
        ),
      ];
    }
    final int last = levels.length - 1;
    final int at = levels.indexOf(current);
    return <Widget>[
      KeyedSubtree(
        key: key,
        child: AdaptiveSettingsSegmentedRow<bool>(
          title: t.ai_provider_reasoning,
          segments: <ButtonSegment<bool>>[
            ButtonSegment<bool>(
              value: false,
              label: Text(t.ai_provider_reasoning_default),
            ),
            ButtonSegment<bool>(
              value: true,
              label: Text(t.ai_provider_reasoning_custom),
            ),
          ],
          selected: at >= 0,
          onChanged: (bool custom) => choose(
            custom
                ? (levels.contains(AiReasoningEffort.medium)
                      ? AiReasoningEffort.medium
                      : levels.last)
                : AiReasoningEffort.none,
          ),
        ),
      ),
      if (at >= 0)
        KeyedSubtree(
          key: ValueKey<String>('ai-provider-$index-reasoning-level'),
          child: AdaptiveSettingsSliderRow(
            title: t.ai_provider_reasoning_level,
            intensity: true,
            value: at.toDouble(),
            max: last.toDouble(),
            divisions: last,
            readout: _reasoningLabel(current),
            onChanged: (double value) => choose(levels[value.round()]),
          ),
        ),
    ];
  }

  /// 三档显示的就是**发到 wire 上的那个值**（`reasoning_effort`），翻译它反而会让
  /// 用户对不上厂商文档；「默认」与「关闭」不是发出去的档位名，走翻译。
  String _reasoningLabel(AiReasoningEffort effort) => switch (effort) {
    AiReasoningEffort.none => t.ai_provider_reasoning_default,
    AiReasoningEffort.off => t.ai_provider_reasoning_off,
    AiReasoningEffort.low ||
    AiReasoningEffort.medium ||
    AiReasoningEffort.high => effort.storageKey,
  };
}

/// 单价输入框的初值：没填为空，整数不带「.0」。
String _priceText(double? value) {
  if (value == null) return '';
  return value == value.truncateToDouble()
      ? value.toStringAsFixed(0)
      : '$value';
}

/// 「价格」各输入框（字段 id → 显示文本），与 build 里的字段 id 同一套。
Map<String, String> _pricingTexts(AiModelPricing pricing) => <String, String>{
  'input': _priceText(pricing.inputPerMillion),
  'output': _priceText(pricing.outputPerMillion),
  'cache-read': _priceText(pricing.cacheReadPerMillion),
  'cache-write': _priceText(pricing.cacheWritePerMillion),
  'currency': pricing.currency,
};

/// 一条提供商的编辑中状态。
///
/// baseUrl 以**原始字符串**保存：`Uri` 解析不了的中间态（用户刚打到 `htt`）也必须
/// 能停在输入框里，转成 `Uri` 只发生在落盘时。
class _AiProviderDraft {
  const _AiProviderDraft({
    required this.id,
    required this.presetId,
    required this.name,
    required this.apiKeys,
    required this.baseUrl,
    required this.model,
    required this.protocol,
    required this.reasoningEffort,
    required this.enabled,
    required this.allowInsecureHttp,
    required this.requestsPerMinute,
    this.toolCallingOverride = AiToolCallingOverride.followPreset,
    this.pricing = const AiModelPricing(),
    this.acceptsImages = false,
    this.relay,
  });

  /// 选了一台互联主机后的新草稿：先指向主机的默认提供商，编辑页再现拉清单细选。
  factory _AiProviderDraft.interconnectHost(
    InterconnectHostTarget host, {
    required String id,
  }) => _AiProviderDraft(
    id: id,
    presetId: kAiInterconnectPresetId,
    name: host.displayName,
    apiKeys: const <_AiKeyDraft>[],
    baseUrl: kAiInterconnectPlaceholderBaseUrl.toString(),
    model: '',
    protocol: AiWireProtocol.openAiCompatible,
    reasoningEffort: AiReasoningEffort.none,
    enabled: true,
    allowInsecureHttp: false,
    requestsPerMinute: 0,
    toolCallingOverride: AiToolCallingOverride.forceOff,
    relay: AiRelayTarget(hostId: host.hostId),
  );

  factory _AiProviderDraft.fromConfig(AiProviderConfig config) =>
      _AiProviderDraft(
        id: config.id,
        presetId: config.presetId,
        name: config.name,
        apiKeys: _AiKeyDraft.listFrom(config.apiKeys),
        baseUrl: config.baseUrl.toString(),
        model: config.model,
        protocol: config.protocol,
        reasoningEffort: config.reasoningEffort,
        enabled: config.enabled,
        allowInsecureHttp: config.allowInsecureHttp,
        requestsPerMinute: config.requestsPerMinute,
        toolCallingOverride: config.toolCallingOverride,
        pricing: config.pricing,
        acceptsImages: config.acceptsImages,
        relay: config.relay,
      );

  /// 选了一家预设后的新草稿。
  ///
  /// 不经 [AiProviderConfig.fromPreset]：那是**已校验**的配置构造，「自定义」预设
  /// 地址为空，构造器当场抛 ArgumentError——以前这一项点了什么都不会发生（异常从
  /// setState 里冒出去，草稿没加上）。草稿本来就允许是无效中间态，填好地址后
  /// 由 [toConfig] 校验落盘。字段默认值与 [AiProviderConfig.fromPreset] 一致。
  factory _AiProviderDraft.fromPreset(
    AiProviderPreset preset, {
    required String id,
  }) => _AiProviderDraft(
    id: id,
    presetId: preset.id,
    name: preset.displayName,
    apiKeys: <_AiKeyDraft>[_AiKeyDraft.empty()],
    baseUrl: preset.baseUrl,
    model: preset.suggestedModel,
    protocol: preset.protocol,
    reasoningEffort: AiReasoningEffort.none,
    enabled: true,
    // 本地服务默认地址是 loopback HTTP，不勾这个开关就连构造都过不去。
    allowInsecureHttp: preset.isLocal,
    requestsPerMinute: 0,
  );

  final String id;
  final String presetId;
  final String name;

  /// 至少一项（可能是空白输入框）：编辑页总有一处可以填 key，「列表为空」不必
  /// 在渲染与删除里各写一遍特判。
  final List<_AiKeyDraft> apiKeys;
  final String baseUrl;
  final String model;
  final AiWireProtocol protocol;
  final AiReasoningEffort reasoningEffort;
  final bool enabled;
  final bool allowInsecureHttp;

  /// 每分钟请求上限；0 = 不限（见 [AiProviderConfig.requestsPerMinute]）。
  final int requestsPerMinute;

  /// AI 助手的 tool calling 能力覆盖（spec 2026-10-26 §7.2）：本地模型 / 部分兼容
  /// 端点不稳定时用户可以强制关（走 JSON 降级），或对预设标成不支持的端点强制开。
  final AiToolCallingOverride toolCallingOverride;

  /// 模型单价（见 [AiProviderConfig.pricing]）。
  final AiModelPricing pricing;

  /// 所配模型能收图（见 [AiProviderConfig.acceptsImages]）。
  final bool acceptsImages;

  /// 非 null = 互联主机提供商（见 [AiProviderConfig.relay]）。
  final AiRelayTarget? relay;

  String get presetDisplayName => relay != null
      ? t.ai_provider_preset_interconnect
      : aiProviderPresetById(presetId)?.displayName ?? presetId;

  /// 列表行 / 编辑页标题：名称清空时回落到预设名，不显示一行空白。
  String get displayName => name.trim().isEmpty ? presetDisplayName : name;

  _AiProviderDraft copyWith({
    String? name,
    List<_AiKeyDraft>? apiKeys,
    String? baseUrl,
    String? model,
    AiWireProtocol? protocol,
    AiReasoningEffort? reasoningEffort,
    bool? enabled,
    bool? allowInsecureHttp,
    int? requestsPerMinute,
    AiToolCallingOverride? toolCallingOverride,
    AiModelPricing? pricing,
    bool? acceptsImages,
    AiRelayTarget? relay,
  }) => _AiProviderDraft(
    id: id,
    presetId: presetId,
    name: name ?? this.name,
    apiKeys: apiKeys ?? this.apiKeys,
    baseUrl: baseUrl ?? this.baseUrl,
    model: model ?? this.model,
    protocol: protocol ?? this.protocol,
    reasoningEffort: reasoningEffort ?? this.reasoningEffort,
    enabled: enabled ?? this.enabled,
    allowInsecureHttp: allowInsecureHttp ?? this.allowInsecureHttp,
    requestsPerMinute: requestsPerMinute ?? this.requestsPerMinute,
    toolCallingOverride: toolCallingOverride ?? this.toolCallingOverride,
    pricing: pricing ?? this.pricing,
    acceptsImages: acceptsImages ?? this.acceptsImages,
    relay: relay ?? this.relay,
  );

  /// 有效即返回配置，否则 null。
  ///
  /// 校验完全交给 [AiProviderConfig] 的构造器——那里是地址合法性与明文 HTTP 放行
  /// 的唯一真相源。在 UI 再抄一份判据必然与它漂移。
  AiProviderConfig? toConfig() {
    final AiRelayTarget? relay = this.relay;
    if (relay != null) {
      try {
        return AiProviderConfig.interconnectHost(
          id: id,
          name: name,
          relay: relay,
          model: model,
          enabled: enabled,
          toolCallingOverride: toolCallingOverride,
          acceptsImages: acceptsImages,
        );
      } on ArgumentError {
        return null;
      }
    }
    final Uri? parsed = Uri.tryParse(baseUrl.trim());
    if (parsed == null) return null;
    try {
      return AiProviderConfig(
        id: id,
        presetId: presetId,
        name: name,
        baseUrl: parsed,
        apiKeys: <AiApiKey>[
          for (final _AiKeyDraft key in apiKeys)
            AiApiKey(key.value, enabled: key.enabled),
        ],
        model: model,
        protocol: protocol,
        reasoningEffort: reasoningEffort,
        enabled: enabled,
        allowInsecureHttp: allowInsecureHttp,
        requestsPerMinute: requestsPerMinute < 0 ? 0 : requestsPerMinute,
        toolCallingOverride: toolCallingOverride,
        pricing: pricing,
        acceptsImages: acceptsImages,
      );
    } on ArgumentError {
      return null;
    }
  }

  /// 输入框下方的错误提示；空地址不报错（还没开始填）。
  String? get baseUrlError {
    if (baseUrl.trim().isEmpty) return null;
    if (toConfig() != null) return null;
    // 明文 HTTP 被挡是最常见的一种「地址看着没错却存不下」（本地 Ollama /
    // LM Studio 全是 http://localhost），单独给一句话，否则用户会反复检查地址本身。
    final Uri? parsed = Uri.tryParse(baseUrl.trim());
    final bool plainHttpBlocked =
        parsed != null &&
        parsed.scheme == 'http' &&
        !allowInsecureHttp &&
        parsed.host.isNotEmpty;
    return plainHttpBlocked
        ? t.ai_provider_allow_http_summary
        : t.ai_provider_base_url_invalid;
  }
}

/// 编辑中的一把 API Key。[uid] 只活在本进程，给输入框一个跟着 key 走的身份
/// （删掉前面一把时后面的输入框不能错位）；不进持久化。
class _AiKeyDraft {
  _AiKeyDraft(this.value, {this.enabled = true}) : uid = _nextUid++;

  _AiKeyDraft._keep(this.uid, this.value, this.enabled);

  factory _AiKeyDraft.empty() => _AiKeyDraft('');

  /// 已存的 key 列表 → 草稿；一把都没有时给一个空白输入框。
  static List<_AiKeyDraft> listFrom(List<AiApiKey> keys) => keys.isEmpty
      ? <_AiKeyDraft>[_AiKeyDraft.empty()]
      : <_AiKeyDraft>[
          for (final AiApiKey key in keys)
            _AiKeyDraft(key.value, enabled: key.enabled),
        ];

  static int _nextUid = 0;

  final int uid;
  final String value;
  final bool enabled;

  _AiKeyDraft copyWith({String? value, bool? enabled}) =>
      _AiKeyDraft._keep(uid, value ?? this.value, enabled ?? this.enabled);
}

/// 探测状态：进行中 / 有结论。
class _ProbeState {
  const _ProbeState.running() : running = true, ok = false, message = '';

  const _ProbeState.done({required this.ok, required this.message})
    : running = false;

  final bool running;
  final bool ok;
  final String message;
}

/// [_AiChoiceButton] 当前值文字的最大宽（提供商 / 模型名普遍偏长，超出省略）。
const double _kAiChoiceLabelMaxWidth = 200;

/// MD3 形态的水平几何：按钮左右内边距（显式钉在按钮 style 上，不吃主题默认值）、
/// 值与下拉箭头的间距、箭头尺寸。
const double _kAiChoiceButtonHorizontalPadding = 12;
const double _kAiChoiceArrowGap = 2;
const double _kAiChoiceArrowSize = 22;

/// MD3 [_AiChoiceButton] 的最大宽度：由上面几项推出，与按钮布局同源。
const double _kAiChoiceMd3MaxWidth =
    2 * _kAiChoiceButtonHorizontalPadding +
    _kAiChoiceLabelMaxWidth +
    _kAiChoiceArrowGap +
    _kAiChoiceArrowSize;

/// [_AiChoiceButton] 在当前设计系统下的最大宽度：给 [AdaptiveSettingsRow.trailingWidth]，
/// 让行的堆叠判据跟着按钮走（改 [_kAiChoiceLabelMaxWidth] 判据自动跟上）。
double _aiChoiceMaxWidth(BuildContext context) =>
    _AiChoiceSkin.of(context).maxWidth(context);

/// [_AiChoiceButton] 的两套实现（样式契约）：按钮外观与它的最大宽度出自同一套，
/// 行的堆叠判据（[_aiChoiceMaxWidth]）不会与画出来的按钮对不上。
sealed class _AiChoiceSkin implements FushiSkinStyle {
  const _AiChoiceSkin();

  static _AiChoiceSkin of(BuildContext context) =>
      fushiStyleBySkin<_AiChoiceSkin>(
        context,
        material: () => const _AiChoiceMaterialSkin(),
        apple: () => const _AiChoiceAppleSkin(),
      );

  /// 按钮的最大宽度。
  double maxWidth(BuildContext context);

  /// 按钮本体。
  Widget button(BuildContext context, _AiChoiceButtonState state);
}

/// MD3：无底文字按钮 + `arrow_drop_down`，最大宽 [_kAiChoiceMd3MaxWidth]。
final class _AiChoiceMaterialSkin extends _AiChoiceSkin {
  const _AiChoiceMaterialSkin();

  @override
  double maxWidth(BuildContext context) => _kAiChoiceMd3MaxWidth;

  @override
  Widget button(BuildContext context, _AiChoiceButtonState state) =>
      state._buildMaterial(context);
}

/// Apple：共享的 [GlassSettingsPopUpButton]，最大宽是它的最大面宽。
final class _AiChoiceAppleSkin extends _AiChoiceSkin {
  const _AiChoiceAppleSkin();

  @override
  double maxWidth(BuildContext context) =>
      GlassSettingsPopUpButton.maxFaceWidth(
        context,
        maxLabelWidth: _kAiChoiceLabelMaxWidth,
      );

  @override
  Widget button(BuildContext context, _AiChoiceButtonState state) =>
      GlassSettingsPopUpButton(
        semanticLabel: state.widget.semanticLabel,
        labels: state.widget.labels,
        selectedIndex: state.widget.selectedIndex,
        onChanged: state.widget.onChanged,
        maxLabelWidth: _kAiChoiceLabelMaxWidth,
      );
}

/// 设置行尾的单选弹出按钮：当前值 + 下拉箭头，点开菜单（当前项打勾）。
///
/// - Apple：共享的 [GlassSettingsPopUpButton]（macOS 弹出按钮 / iOS pull-down）；
/// - MD3：无底文字按钮 + `arrow_drop_down`，点开 MD3 菜单（[showFushiMenu]）。
///
/// 当前值是独立的一段文字（不和说明拼在一起），整枚按钮是一个焦点停靠点，
/// Enter / 手柄 A 打开菜单。
class _AiChoiceButton extends StatefulWidget {
  const _AiChoiceButton({
    required this.labels,
    required this.selectedIndex,
    required this.onChanged,
    required this.semanticLabel,
    super.key,
  });

  final List<String> labels;
  final int? selectedIndex;
  final ValueChanged<int> onChanged;
  final String semanticLabel;

  @override
  State<_AiChoiceButton> createState() => _AiChoiceButtonState();
}

class _AiChoiceButtonState extends State<_AiChoiceButton> {
  final GlobalKey _anchorKey = GlobalKey();
  bool _open = false;

  Future<void> _openMenu() async {
    if (_open || widget.labels.isEmpty) return;
    final BuildContext? anchor = _anchorKey.currentContext;
    if (anchor == null) return;
    _open = true;
    final int? picked = await showFushiMenu<int>(
      context: context,
      // 锚在按钮底边（与改造前同位），换算交给菜单路由的 Overlay。
      positionBuilder: fushiMenuAnchorPosition(
        anchor,
        rect: (Size size) => Rect.fromLTWH(0, size.height, size.width, 0),
      ),
      initialValue: widget.selectedIndex,
      semanticLabel: widget.semanticLabel,
      // 按钮只有当前值那么宽，菜单不跟着缩——提供商 / 模型名普遍偏长。
      constraints: const BoxConstraints(minWidth: 200, maxWidth: 360),
      items: <PopupMenuEntry<int>>[
        for (int i = 0; i < widget.labels.length; i++)
          CheckedPopupMenuItem<int>(
            value: i,
            checked: i == widget.selectedIndex,
            child: Text(
              widget.labels[i],
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
    );
    _open = false;
    if (!mounted || picked == null) return;
    if (picked != widget.selectedIndex) widget.onChanged(picked);
  }

  @override
  Widget build(BuildContext context) =>
      _AiChoiceSkin.of(context).button(context, this);

  Widget _buildMaterial(BuildContext context) {
    final int? selected = widget.selectedIndex;
    final String value =
        selected != null && selected >= 0 && selected < widget.labels.length
        ? widget.labels[selected]
        : '';
    final ThemeData theme = Theme.of(context);
    return KeyedSubtree(
      key: _anchorKey,
      child: FushiMenuPressHold(
        onOpen: widget.labels.isEmpty ? null : () => unawaited(_openMenu()),
        child: FushiTextButton(
          onPressed: () => unawaited(_openMenu()),
          // 内边距显式钉住：[_kAiChoiceMd3MaxWidth] 按它推按钮最大宽。
          style: const ButtonStyle(
            padding: WidgetStatePropertyAll<EdgeInsetsGeometry>(
              EdgeInsets.symmetric(
                horizontal: _kAiChoiceButtonHorizontalPadding,
              ),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: _kAiChoiceLabelMaxWidth,
                ),
                child: Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
              ),
              const SizedBox(width: _kAiChoiceArrowGap),
              FushiIcon(
                FushiIcons.dropDown,
                size: _kAiChoiceArrowSize,
                color: theme.colorScheme.primary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
