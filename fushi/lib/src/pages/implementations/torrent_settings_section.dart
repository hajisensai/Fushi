import 'dart:async';

import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi/src/media/downloads/download_preferences.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_detail_page.dart';
import 'package:fushi/src/sync/sync_settings_schema.dart'
    show buildInterconnectDestination;
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/settings/settings_schema_widgets.dart'
    show SettingsSectionFooter;
import 'package:fushi/src/settings/settings_search.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/storage/download_save_root.dart';
import 'package:fushi_engine/sync/host_identity.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show isEinkTheme;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleRow, settingsAppleRowInset;
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/models/module_registry.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/storage/download_layout.dart';
import 'package:fushi/src/storage/download_root_migrator.dart';
import 'package:fushi/src/sync/interconnect_download_manager.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';

part 'download_location_section.dart';

/// 下载后端配置（后端二选一 + qb 连接 / 内置引擎限速·上传·做种·内存·连接数）。
/// 从「设置→视频」搬到「下载」页——下载既已独立成页，配置就该在页内，不再埋进
/// 视频设置。所有字段写 `QbConnectionConfig`（即时生效到内置引擎）。
///
/// [common] = [execution] + 选下载器 + [limits]（设置页「下载」分类首页）；
/// [backend] = 选下载器 + 它的连接信息（「浏览 › 下载设置」的第一节）。
enum TorrentSettingsScope {
  all,
  common,
  execution,
  backend,
  connection,
  limits,
  trackers,
  advanced;

  bool _covers(TorrentSettingsScope block) =>
      this == block ||
      switch (this) {
        all => true,
        common => block == execution || block == backend || block == limits,
        backend => block == connection,
        _ => false,
      };
}

/// 当前生效的下载配置（未配置 = 默认值）。设置页与控制通道共用。
QbConnectionConfig currentTorrentConfig(AppModel appModel) =>
    effectiveTorrentConfig(appModel.prefsRepo.qbConnectionConfig);

/// 改一处下载配置并写穿（即时生效到内置引擎）。设置页与控制通道共用。
Future<void> updateTorrentConfig(
  AppModel appModel,
  QbConnectionConfig Function(QbConnectionConfig c) mutate,
) => appModel.downloadCenter.full.setQbConnectionConfig(
  mutate(currentTorrentConfig(appModel)),
);

/// 按 [config] 解析后端并探测连通性（qb = WebUI 版本号）。设置页与控制通道共用。
Future<TorrentProbeOutcome> probeTorrentConnection(
  AppModel appModel,
  QbConnectionConfig config,
) async {
  final TorrentBackend backend = appModel.downloadCenter.full
      .createTorrentBackend(config);
  try {
    return await backend.probeConnection();
  } finally {
    backend.close();
  }
}

/// 把 tracker 订阅地址写进配置，再立即拉取一次（强制刷新）。设置页与控制通道共用。
Future<List<String>> refreshTorrentTrackerSubscription(
  AppModel appModel,
  String sourceUrl,
) async {
  final String url = sourceUrl.trim();
  await updateTorrentConfig(
    appModel,
    (QbConnectionConfig c) => c.copyWith(trackerSubscriptionUrl: url),
  );
  return appModel.downloadCenter.full.refreshTrackerSubscription(
    sourceUrl: url,
  );
}

/// 「下载执行设备」的候选：已配对且启用的互联地址（含同一台 host 的多条）。
/// 库没开（测试 seam / 极早期）就是没有 host。设置页与控制通道共用。
Future<DownloadExecutionHosts> loadDownloadExecutionHosts(
  AppModel appModel,
) async {
  if (!appModel.isDatabaseReady) {
    return (
      book: HostIdentityBook<FushiClientUrl>(const <FushiClientUrl>[]),
      enabled: const <FushiClientUrl>[],
    );
  }
  final HostIdentityBook<FushiClientUrl> book = await SyncRepository(
    appModel.database,
  ).getHostIdentityBook();
  return (
    book: book,
    enabled: book.rows
        .where((FushiClientUrl u) => u.enabled)
        .toList(growable: false),
  );
}

/// 能当下载执行设备的配对地址：完整的身份账（身份按全部配对行判）+ 其中启用的行。
typedef DownloadExecutionHosts = ({
  HostIdentityBook<FushiClientUrl> book,
  List<FushiClientUrl> enabled,
});

/// [hosts] 里每台启用的 host 一个代表（[interconnectPeerRepresentatives]）。
List<FushiClientUrl> downloadExecutionHostChoices(
  DownloadExecutionHosts hosts,
) => interconnectPeerRepresentatives(hosts.book, hosts.enabled);

/// [url] 所属的那台启用的 host 的代表；不在启用的配对里 → null。
FushiClientUrl? downloadExecutionHostOf(
  DownloadExecutionHosts hosts,
  String url,
) => interconnectPeerRepresentativeOf(hosts.book, url, hosts.enabled);

/// [host] 在 [hosts] 里判出的 hostId（[HostIdentity.of]）；认不出 hostId → 空串。
String downloadExecutionHostIdOf(
  DownloadExecutionHosts hosts,
  FushiClientUrl host,
) => switch (hosts.book.identityOf(host)) {
  HostIdIdentity(:final String hostId) => hostId,
  _ => '',
};

/// 下载目录不可用原因的人读文案。设置页与控制通道共用。
String downloadSaveRootIssueMessage(DownloadSaveRootIssue issue) {
  switch (issue) {
    case DownloadSaveRootIssue.notAbsolute:
      return t.download_save_root_not_absolute;
    case DownloadSaveRootIssue.createFailed:
      return t.download_save_root_create_failed;
    case DownloadSaveRootIssue.notWritable:
      return t.download_save_root_not_writable;
  }
}

/// 数字行右侧输入框的宽。
const double kTorrentNumberFieldWidth = 120;

/// 当前下载器的显示名（单选卡与左栏副标题共用）。
String torrentBackendLabel(String backend) => switch (backend) {
  QbConnectionConfig.backendEmbedded =>
    t.video_setting_torrent_backend_embedded,
  QbConnectionConfig.backendFushiHost =>
    t.video_setting_torrent_backend_fushi_host,
  _ => t.video_setting_torrent_backend_qb,
};

/// 下载器单选卡。
///
/// @design dual
/// 底色 / 选中边取语义色：Fushi 实色卡 + 主色边，墨水屏黑白描边，Apple 分组底 +
/// 强调色边；点按、焦点环与按压反馈由 [FushiAppleRow] 按设计系统画。
class _BackendChoiceCards extends StatelessWidget {
  const _BackendChoiceCards({required this.selected, required this.onChanged});

  final String selected;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints constraints) {
      final List<Widget> cards = <Widget>[
        _card(
          context,
          QbConnectionConfig.backendEmbedded,
          t.download_backend_embedded_hint,
        ),
        _card(
          context,
          QbConnectionConfig.backendQbittorrent,
          t.download_backend_qb_hint,
        ),
        _card(
          context,
          QbConnectionConfig.backendFushiHost,
          t.download_backend_fushi_host_hint,
        ),
      ];
      if (constraints.maxWidth < 640) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (int i = 0; i < cards.length; i++) ...<Widget>[
              if (i > 0) const SizedBox(height: 10),
              cards[i],
            ],
          ],
        );
      }
      return IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (int i = 0; i < cards.length; i++) ...<Widget>[
              if (i > 0) const SizedBox(width: 14),
              Expanded(child: cards[i]),
            ],
          ],
        ),
      );
    },
  );

  Widget _card(BuildContext context, String value, String hint) {
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final bool active = value == selected;
    final bool eink = isEinkTheme(context);
    const BorderRadius radius = BorderRadius.all(Radius.circular(20));
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: active,
      child: FushiPressScale(
        child: AnimatedContainer(
          duration: fushiMotionDuration(context, FushiMotion.short),
          curve: FushiMotion.standard,
          decoration: BoxDecoration(
            color: eink ? Colors.transparent : roles.groupedSurface,
            borderRadius: radius,
            border: Border.all(
              width: 2,
              color: active
                  ? roles.accent
                  : eink
                  ? Theme.of(context).colorScheme.outlineVariant
                  : Colors.transparent,
            ),
          ),
          child: FushiAppleRow(
            key: ValueKey<String>('downloads.backend.$value'),
            borderRadius: radius,
            onTap: active ? () {} : () => onChanged(value),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          torrentBackendLabel(value),
                          style: context.fushiType.titleMediumEmphasized,
                        ),
                      ),
                      const SizedBox(width: 8),
                      FushiIcon(
                        active ? FushiIcons.success : FushiIcons.radioUnchecked,
                        size: 22,
                        color: active ? roles.accent : roles.secondaryLabel,
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    hint,
                    style: context.fushiType.bodySmall.copyWith(
                      color: roles.secondaryLabel,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class TorrentSettingsSection extends ConsumerStatefulWidget {
  const TorrentSettingsSection({
    super.key,
    this.embeddedSupportedOverride,
    this.scope = TorrentSettingsScope.all,
  });

  /// 仅测试注入：覆盖「本平台是否有内置引擎」的判据（BUG-1207 的平台门控）。
  /// null = 用真实 `dart:io` 平台判断。照搬 `book_import_dialog.dart` 的
  /// `ocrEntryDesktopOverride` 范式——`Platform` 不可 override，不给注入口就
  /// 只能退回源码扫描守卫，测不到真实渲染行为。
  final bool? embeddedSupportedOverride;
  final TorrentSettingsScope scope;

  @override
  ConsumerState<TorrentSettingsSection> createState() =>
      _TorrentSettingsSectionState();
}

class _TorrentSettingsSectionState
    extends ConsumerState<TorrentSettingsSection> {
  /// 本平台是否具备内置引擎（桌面 + Android）。
  ///
  /// 走 [DownloadCenterHost.supportsEmbeddedTorrent] 这**一个**真相源，不再手抄
  /// `Platform.isXxx` 串——判据抄成两份，某次加平台时 UI 和运行时后端解析就会
  /// 悄悄分叉（一边显示得出选择器、另一边解析不出后端）。
  bool get _supportsEmbedded =>
      widget.embeddedSupportedOverride ??
      ref.read(appProvider).downloadCenter.full.supportsEmbeddedTorrent;

  QbConnectionConfig get _config => currentTorrentConfig(ref.read(appProvider));

  /// 「测试连接」进行中（按钮禁用防重入）。
  bool _probing = false;

  /// 上一次「测试连接」的结果；配置一改就作废。
  String? _probeResult;

  /// 本页改过几次下载配置；测试途中改了就丢弃那次的结论。
  int _configEpoch = 0;

  bool _fetchingTrackers = false;
  List<String> _trackerPreview = const <String>[];
  String? _trackerFetchError;

  /// 已配对且启用的互联 host（「下载执行设备」下拉的候选）。
  List<FushiClientUrl> _pairedHosts = const <FushiClientUrl>[];

  /// 配对身份账 + 全部已启用地址（含同一台 host 的多条），用于把偏好里的地址归到它的 host。
  DownloadExecutionHosts _paired = (
    book: HostIdentityBook<FushiClientUrl>(const <FushiClientUrl>[]),
    enabled: const <FushiClientUrl>[],
  );

  /// 分类输入框：持 controller 是为了失焦回填——清空时存储侧兜底 'fushi'，
  /// 失焦把实际生效值写回输入框，所见即所得（不再「显示空、实际 fushi」）。
  late final TextEditingController _categoryCtrl;
  late final FocusNode _categoryFocus;
  late final TextEditingController _trackerUrlCtrl;

  @override
  void initState() {
    super.initState();
    // Some scopes never build these fields. Initialize while ref is active,
    // rather than letting disposal evaluate a lazy provider-backed initializer.
    final QbConnectionConfig config = _config;
    _categoryCtrl = TextEditingController(text: config.category);
    _categoryFocus = FocusNode()..addListener(_onCategoryFocusChanged);
    _trackerUrlCtrl = TextEditingController(
      text: config.trackerSubscriptionUrl,
    );
    unawaited(_loadPairedHosts());
  }

  Future<void> _loadPairedHosts() async {
    // 配对清单在 DB 的 preferences 表里；库没开（测试 seam / 极早期）就是没有 host。
    final DownloadExecutionHosts hosts = await loadDownloadExecutionHosts(
      ref.read(appProvider),
    );
    if (mounted) {
      setState(() {
        _paired = hosts;
        // 同一台 host 的多条地址只列一次（身份代表稳定，存进偏好不会变孤儿）。
        _pairedHosts = downloadExecutionHostChoices(hosts);
      });
    }
  }

  /// 当前偏好里的执行设备；不在配对清单里（已解绑）时退回本机显示。
  ///
  /// 顺手把偏好也清掉：只改显示的话，设置页写着「本机」而实际下载仍按那个死地址
  /// 报「执行设备连不上」，用户看不出所以然（解析侧另有一层「不在清单就回本机」
  /// 的兜底，这里是让持久值本身自愈）。
  String _executionHostValue(AppModel appModel) {
    final String url = appModel.prefsRepo.downloadExecutionHostUrl;
    if (url.isEmpty) return '';
    // 按所属 host 匹配：偏好里存的那条地址可能是该 host 的另一条（旧版本存的、
    // 或 host 换过 IP），只要那台 host 还在清单里就显示它。
    final FushiClientUrl? host = downloadExecutionHostOf(_paired, url);
    if (host != null) return host.url;
    unawaited(appModel.prefsRepo.setDownloadExecutionHostUrl(''));
    return '';
  }

  void _onCategoryFocusChanged() {
    if (_categoryFocus.hasFocus) return;
    final String effective = _config.category;
    if (_categoryCtrl.text.trim() != effective) {
      _categoryCtrl.text = effective;
    }
  }

  @override
  void dispose() {
    _categoryFocus.removeListener(_onCategoryFocusChanged);
    _categoryFocus.dispose();
    _categoryCtrl.dispose();
    _trackerUrlCtrl.dispose();
    super.dispose();
  }

  Future<void> _commit(
    QbConnectionConfig Function(QbConnectionConfig c) mutate,
  ) async {
    await updateTorrentConfig(ref.read(appProvider), mutate);
    _configEpoch++;
    if (mounted) setState(() => _probeResult = null);
  }

  /// 测试与下载后端的连通性（按当前配置解析后端；qb = WebUI 版本号）。结果写在
  /// 「测试连接」那一行里；失败时透传后端给的具体原因（BUG-1295：网络不通 / 账密错 /
  /// qb 封 IP 此前折叠成同一句「检查地址与账号密码」，无从自查）。
  Future<void> _probeConnection() async {
    if (_probing) return;
    final int epoch = _configEpoch;
    setState(() {
      _probing = true;
      _probeResult = null;
    });
    final TorrentProbeOutcome probe = await probeTorrentConnection(
      ref.read(appProvider),
      _config,
    );
    final String? version = probe.version;
    final String? failure = probe.failure;
    if (!mounted) return;
    setState(() {
      _probing = false;
      // 测试途中改了配置：这次的结论说的是旧配置，不写上去。
      if (epoch != _configEpoch) return;
      _probeResult = version != null
          ? t.download_test_connection_ok(version: version)
          : failure != null && failure.isNotEmpty
          ? t.download_test_connection_failed_reason(message: failure)
          : t.download_test_connection_failed;
    });
  }

  Widget _probeRow(String id) => _actionRow(
    id: id,
    title: t.download_test_connection,
    subtitle: _probeResult,
    busy: _probing,
    onTap: _probeConnection,
  );

  Future<void> _refreshTrackers() async {
    if (_fetchingTrackers) return;
    final String sourceUrl = _trackerUrlCtrl.text.trim();
    setState(() {
      _fetchingTrackers = true;
      _trackerFetchError = null;
    });
    try {
      final List<String> trackers = await refreshTorrentTrackerSubscription(
        ref.read(appProvider),
        sourceUrl,
      );
      if (!mounted) return;
      setState(() => _trackerPreview = trackers);
    } on Exception catch (error) {
      if (!mounted) return;
      setState(() {
        _trackerPreview = const <String>[];
        _trackerFetchError = error.toString();
      });
    } finally {
      if (mounted) setState(() => _fetchingTrackers = false);
    }
  }

  static int _nonNegInt(String v) {
    final int n = int.tryParse(v.trim()) ?? 0;
    return n < 0 ? 0 : n;
  }

  static double _nonNegDouble(String v) {
    final double n = double.tryParse(v.trim()) ?? 0;
    return (n.isFinite && n > 0) ? n : 0;
  }

  /// 一个真正的设置分组：[AdaptiveSettingsSection]（MD3 分段卡 / Apple inset
  /// grouped）+ 可选组外标题 + 可选脚注。空分组整块不渲染。
  ///
  /// [key] 锚定分组身份：上传 / 反吸血开关会让后面的行与分组增删，没有 key 时
  /// 同类型相邻分组会按位置错配旧 State（输入框残留上一组的文字）。
  Widget _group({
    required String key,
    required List<Widget> rows,
    String? title,
    String? footer,
  }) {
    if (rows.isEmpty) return SizedBox.shrink(key: ValueKey<String>(key));
    final bool attachFooter = settingsAppleRowInset(context) != null;
    return Column(
      key: ValueKey<String>(key),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // Apple：脚注归分组管，贴在自己的卡片下方。
        AdaptiveSettingsSection(
          title: title,
          footer: footer != null && attachFooter
              ? SettingsSectionFooter(footer, attached: true)
              : null,
          children: rows,
        ),
        if (footer != null && !attachFooter) SettingsSectionFooter(footer),
      ],
    );
  }

  /// 输入行：标题 + 说明在上、输入框在下撑满行宽（与 schema 的
  /// `SettingsTextItem` / `SettingsNumberItem` 同一种行，BUG-1858 的「输入框吃满
  /// 内容区」宽度规则由行自己承接）。
  ///
  /// [subtitle] 是常驻说明（讲清输入框自身讲不完的生效边界）；[hint] 是输入后即
  /// 消失的占位提示（「0 = 不限」这类短句）。
  Widget _inputRow({
    required String id,
    required String label,
    String? initial,
    String? hint,
    String? subtitle,
    bool obscure = false,
    TextInputType keyboard = TextInputType.text,
    TextEditingController? controller,
    FocusNode? focusNode,
    required ValueChanged<String> onChanged,
  }) {
    assert(
      (initial == null) != (controller == null),
      'initial 与 controller 二选一',
    );
    return SettingsSearchTarget(
      key: ValueKey<String>(id),
      id: id,
      child: AdaptiveSettingsRow(
        title: label,
        subtitle: subtitle,
        controlBelow: true,
        trailing: AdaptiveSettingsTextField(
          controller: controller,
          focusNode: focusNode,
          initialValue: initial,
          obscureText: obscure,
          keyboardType: keyboard,
          hintText: hint,
          onChanged: onChanged,
        ),
      ),
    );
  }

  /// 数字行：标题在左、窄输入框在右（Apple 下仍是系统表单行，标题交给字段）。
  Widget _numRow({
    required String id,
    required String label,
    required String initial,
    String? hint,
    String? subtitle,
    bool decimal = false,
    required ValueChanged<String> onChanged,
  }) {
    final Widget field = AdaptiveSettingsTextField(
      initialValue: initial,
      keyboardType: TextInputType.numberWithOptions(decimal: decimal),
      // 0 显示成空框：没有专门的占位时也要看得出当前是 0。
      hintText: hint ?? '0',
      onChanged: onChanged,
    );
    // 墨水屏的输入框自带边框与软键盘按钮，同宽就只剩半个占位字。
    final double width = isEinkTheme(context)
        ? kTorrentNumberFieldWidth + 48
        : kTorrentNumberFieldWidth;
    return SettingsSearchTarget(
      key: ValueKey<String>(id),
      id: id,
      child: FushiContentSkinSwitch(
        apple: (_) => AdaptiveSettingsRow(
          title: label,
          subtitle: subtitle,
          controlBelow: true,
          trailingWidth: width,
          trailing: field,
        ),
        material: (_) => AdaptiveSettingsRow(
          title: label,
          subtitle: subtitle,
          trailingWidth: width,
          trailing: SizedBox(width: width, child: field),
        ),
      ),
    );
  }

  Widget _switch({
    required String id,
    required String label,
    String? subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return SettingsSearchTarget(
      key: ValueKey<String>(id),
      id: id,
      child: AdaptiveSettingsSwitchRow(
        title: label,
        subtitle: subtitle,
        value: value,
        onChanged: onChanged,
      ),
    );
  }

  /// 动作行（测试连接 / 拉取 tracker）：整行是一个焦点停靠点，进行中行尾转圈。
  /// 进行中不摘掉 onTap——摘掉会让行从焦点注册表里消失，手柄焦点当场丢失；
  /// 防重入由动作本身的 in-flight 守卫负责。
  Widget _actionRow({
    required String id,
    required String title,
    String? subtitle,
    required bool busy,
    required VoidCallback onTap,
  }) {
    return AdaptiveSettingsRow(
      key: ValueKey<String>(id),
      title: title,
      subtitle: subtitle,
      onTap: onTap,
      trailing: busy
          ? const SizedBox(
              width: 18,
              height: 18,
              child: FushiCircularProgressIndicator(strokeWidth: 2),
            )
          : null,
    );
  }

  /// 限速输入框下方那句「限速管不管局域网」的说明，**必须**随
  /// [QbConnectionConfig.limitLocalPeers] 变化：开关关着时限速确实放过局域网
  /// peer，开着时就不再放过，写死任一句都会让界面上出现与实际行为相反的话。
  static String _lanLimitHelper(QbConnectionConfig c) => c.limitLocalPeers
      ? t.download_rate_limit_lan_included
      : t.download_rate_limit_lan_exempt;

  /// tracker 动作行的状态句（失败原因 / 未拉取 / 拉到几条）。
  String get _trackerStatus => _trackerFetchError != null
      ? t.download_tracker_fetch_failed(message: _trackerFetchError!)
      : _trackerPreview.isEmpty
      ? t.download_tracker_preview_empty
      : t.download_tracker_preview_count(count: _trackerPreview.length);

  /// 用哪个下载器：三张单选卡（宽屏并排、窄屏竖排），卡里写清各自是什么。
  /// 内置引擎排第一：它是本平台的默认（`backendAuto` 解析结果），开箱即用。
  Widget _backendChoice(String backend) => SettingsSearchTarget(
    key: const ValueKey<String>('downloads.backend'),
    id: 'downloads.backend',
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: _BackendChoiceCards(
        selected: backend,
        onChanged: (String value) =>
            _commit((QbConnectionConfig c) => c.copyWith(backend: value)),
      ),
    ),
  );

  /// 互联模块在当前平台 / 模块开关下可见时才给「去配对」入口（关掉时只留说明，不推
  /// 一个空页面）。
  bool _interconnectVisible(AppModel appModel) => isSettingsDestinationVisible(
    SettingsDestinationId.interconnect,
    appModel.moduleVisibility,
  );

  Future<void> _openInterconnectSettings() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) =>
            SettingsDetailPage(destination: buildInterconnectDestination()),
      ),
    );
    // 从互联页回来可能刚配好一台：重新读配对清单。
    if (mounted) unawaited(_loadPairedHosts());
  }

  /// 「下载执行设备」：新任务（含 AI 下视频的整场对话）默认投给哪台已配对的互联
  /// host（设计 §3.3，手机让电脑下）。这一层在「后端」之上——手机不需要知道电脑用的
  /// 是内置引擎还是外接 qb。
  ///
  /// 没配对任何 host 时也渲染一行（说明 + 去配对），而不是整行消失：AI 设置页的
  /// 「交给互联电脑办」链接落在这一行上，未配对时用户得在落点看到这条路怎么打通。
  Widget _executionHostRow(AppModel appModel) {
    return SettingsSearchTarget(
      key: const ValueKey<String>(kDownloadExecutionHostSettingsItemId),
      id: kDownloadExecutionHostSettingsItemId,
      child: _pairedHosts.isEmpty
          ? _executionHostUnpairedRow(appModel)
          : _executionHostPickerRow(appModel),
    );
  }

  Widget _executionHostUnpairedRow(AppModel appModel) {
    final bool canPair = _interconnectVisible(appModel);
    return AdaptiveSettingsRow(
      key: const ValueKey<String>('downloads-execution-host-unpaired'),
      title: t.download_execution_host_title,
      subtitle: t.download_execution_host_unpaired,
      trailing: canPair
          ? FushiIcon(
              FushiIcons.chevronRight,
              size: 20,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            )
          : null,
      onTap: canPair ? () => unawaited(_openInterconnectSettings()) : null,
    );
  }

  /// 「下载后端 = 互联设备」借哪台 host 的引擎。没配对过 → 与执行设备同一个
  /// 「去配对」入口；存 hostId（换地址不换身份）+ 代表地址。
  Widget _engineHostRow(AppModel appModel) {
    final QbConnectionConfig c = _config;
    if (_pairedHosts.isEmpty) return _executionHostUnpairedRow(appModel);
    final String selected =
        _pairedHosts.any((FushiClientUrl h) => h.url == c.remoteHostUrl)
        ? c.remoteHostUrl
        : '';
    return SettingsSearchTarget(
      key: const ValueKey<String>('downloads.engine_host'),
      id: 'downloads.engine_host',
      child: AdaptiveSettingsPickerRow<String>(
        key: const ValueKey<String>('downloads-engine-host'),
        title: t.video_setting_torrent_engine_host_title,
        subtitle: selected.isEmpty
            ? t.download_engine_host_unset
            : t.download_engine_host_hint,
        selected: selected,
        options: <AdaptiveSettingsPickerOption<String>>[
          if (selected.isEmpty)
            AdaptiveSettingsPickerOption<String>(
              value: '',
              label: t.download_engine_host_unset,
            ),
          for (final FushiClientUrl host in _pairedHosts)
            AdaptiveSettingsPickerOption<String>(
              value: host.url,
              label: host.deviceName ?? host.url,
            ),
        ],
        onChanged: (String value) {
          final FushiClientUrl? host = _pairedHosts
              .where((FushiClientUrl h) => h.url == value)
              .firstOrNull;
          if (host == null) return;
          unawaited(
            _commit(
              (QbConnectionConfig c) => c.copyWith(
                remoteHostId: downloadExecutionHostIdOf(_paired, host),
                remoteHostUrl: host.url,
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _executionHostPickerRow(AppModel appModel) {
    return AdaptiveSettingsPickerRow<String>(
      key: const ValueKey<String>('downloads-execution-host'),
      title: t.download_execution_host_title,
      subtitle: t.download_execution_host_hint,
      selected: _executionHostValue(appModel),
      options: <AdaptiveSettingsPickerOption<String>>[
        AdaptiveSettingsPickerOption<String>(
          value: '',
          label: t.download_target_local,
        ),
        for (final FushiClientUrl host in _pairedHosts)
          AdaptiveSettingsPickerOption<String>(
            value: host.url,
            label: t.download_target_remote(
              device: host.deviceName ?? host.url,
            ),
          ),
      ],
      onChanged: (String value) async {
        await appModel.prefsRepo.setDownloadExecutionHostUrl(value);
        if (mounted) setState(() {});
      },
    );
  }

  /// 拉取到的 tracker 清单：分组里的一行，限高可滚、可选中复制。
  Widget _trackerListRow(ThemeData theme) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Padding(
      key: const ValueKey<String>('downloads.tracker_list'),
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacing.rowHorizontal,
        vertical: 10,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 160),
        child: SingleChildScrollView(
          child: SizedBox(
            width: double.infinity,
            child: FushiSelectableText(
              _trackerPreview.join('\n'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final QbConnectionConfig c = _config;
    final AppModel appModel = ref.watch(appProvider.notifier);
    ref.watch(downloadCenterProvider);
    ref.watch(appProvider.select((AppModel m) => m.moduleVisibility));
    ref.watch(
      preferencesRepositoryProvider.select(
        (PreferencesRepository p) =>
            (p.getPref(kQbConnectionConfigPrefKey), p.downloadExecutionHostUrl),
      ),
    );
    final String backend = c.resolveBackend(
      embeddedSupported: _supportsEmbedded,
    );
    final bool isQb = backend == QbConnectionConfig.backendQbittorrent;
    final bool isEmbedded = backend == QbConnectionConfig.backendEmbedded;
    final bool isFushiHost = backend == QbConnectionConfig.backendFushiHost;

    final TorrentSettingsScope scope = widget.scope;
    final bool advanced = scope._covers(TorrentSettingsScope.advanced);
    final bool connection = scope._covers(TorrentSettingsScope.connection);
    final bool trackers = scope._covers(TorrentSettingsScope.trackers);

    // 代理不再在这里配：全应用只有系统设置里的一个代理项，下载发现链路与其它
    // 公网出站共用同一个出口（见 download_timeouts.dart 头注释）。
    //
    // 每一块都是一个真正的设置分组（[_group]），不再是「一整块表单塞进一个
    // 分组行、靠自绘小节标题和内部分割线分段」。
    final List<Widget> groups = <Widget>[
      if (scope._covers(TorrentSettingsScope.execution))
        _group(
          key: 'downloads.group.execution_host',
          rows: <Widget>[_executionHostRow(appModel)],
        ),
      if (scope._covers(TorrentSettingsScope.backend))
        // BUG-1207：无内置引擎的平台（现在只剩 iOS）不渲染选择器——选择器里放一个
        // 够不着的档位，选中后 resolveBackend 会把它规约回 qb，段选状态原地弹回，
        // 比没有选项更糟。改为一句说明交代本平台只有外接 qb。
        if (_supportsEmbedded)
          _backendChoice(backend)
        else
          SettingsSectionFooter(
            t.download_backend_unsupported_note,
            key: const ValueKey<String>('downloads.backend_unsupported'),
          ),

      // 内置引擎没有连接信息要填，只给测试入口。
      if (isEmbedded && connection)
        _group(
          key: 'downloads.group.embedded_status',
          rows: <Widget>[_probeRow('downloads.test_embedded')],
        ),

      // 借互联设备的引擎：选哪台 + 测试连接。
      if (isFushiHost && connection)
        _group(
          key: 'downloads.group.engine_host',
          footer: t.download_engine_host_mapping_hint,
          rows: <Widget>[
            _engineHostRow(appModel),
            _probeRow('downloads.test_engine_host'),
          ],
        ),

      // 外接 qb 连接。
      if (isQb && connection)
        _group(
          key: 'downloads.group.connection',
          rows: <Widget>[
            _inputRow(
              id: 'downloads.video_setting_qb_url',
              label: t.video_setting_qb_url,
              initial: c.baseUrl,
              hint: t.video_setting_qb_url_hint,
              keyboard: TextInputType.url,
              onChanged: (String v) => _commit(
                (QbConnectionConfig c) => c.copyWith(baseUrl: v.trim()),
              ),
            ),
            _inputRow(
              id: 'downloads.video_setting_qb_username',
              label: t.video_setting_qb_username,
              initial: c.username,
              onChanged: (String v) => _commit(
                (QbConnectionConfig c) => c.copyWith(username: v.trim()),
              ),
            ),
            _inputRow(
              id: 'downloads.video_setting_qb_password',
              label: t.video_setting_qb_password,
              initial: c.password,
              obscure: true,
              onChanged: (String v) =>
                  _commit((QbConnectionConfig c) => c.copyWith(password: v)),
            ),
            // 测试连接：probeConnection 早已存在，给用户一个即时验证入口
            // （成功显示 WebUI 版本，失败提示查地址/账号），不必推一次种子试错。
            _probeRow('downloads.test_connection'),
          ],
        ),

      // 内置引擎：下载目录 / 限速 / 上传与做种。
      if (isEmbedded && scope._covers(TorrentSettingsScope.limits)) ...<Widget>[
        // 下载目录已挪到通用的「下载位置」分组（DownloadLocationSection）：下载根
        // 不只属于内置引擎，在线漫画 / 音乐插件 / 发现页下载都落在它下面。
        // 限速默认只约束 session 全局速率：libtorrent 把局域网 peer 归入独立的
        // local peer class，该 class 不受全局上限约束（官方文档明写的默认行为，
        // 家里两台机器互传不该被限）。下面的 limitLocalPeers 开关（默认关）可以
        // 把同一组上限也套到 local peer class。
        // 完整决策记录见 docs/bugs/BUG-1114-local-rig-rate-limit-flake.md。
        //
        // 说明必须随开关走：开着时"不作用于局域网"就是**假话**，界面不能写
        // 一句和实际行为相反的说明。
        _group(
          key: 'downloads.group.limits',
          rows: <Widget>[
            _numRow(
              id: 'downloads.video_setting_torrent_download_limit',
              label: t.video_setting_torrent_download_limit,
              initial: c.downloadLimitKbps == 0 ? '' : '${c.downloadLimitKbps}',
              hint: t.video_setting_torrent_limit_hint,
              subtitle: _lanLimitHelper(c),
              onChanged: (String v) => _commit(
                (QbConnectionConfig c) =>
                    c.copyWith(downloadLimitKbps: _nonNegInt(v)),
              ),
            ),
            _switch(
              id: 'downloads.video_setting_torrent_limit_lan',
              label: t.video_setting_torrent_limit_lan,
              subtitle: t.video_setting_torrent_limit_lan_hint,
              value: c.limitLocalPeers,
              onChanged: (bool v) => _commit(
                (QbConnectionConfig c) => c.copyWith(limitLocalPeers: v),
              ),
            ),
          ],
        ),
        _group(
          key: 'downloads.group.upload',
          rows: <Widget>[
            _switch(
              id: 'downloads.video_setting_torrent_upload_enabled',
              label: t.video_setting_torrent_upload_enabled,
              subtitle: t.video_setting_torrent_upload_enabled_hint,
              value: c.uploadEnabled,
              onChanged: (bool v) => _commit(
                (QbConnectionConfig c) => c.copyWith(uploadEnabled: v),
              ),
            ),
            if (c.uploadEnabled) ...<Widget>[
              _numRow(
                id: 'downloads.video_setting_torrent_upload_limit',
                label: t.video_setting_torrent_upload_limit,
                initial: c.uploadLimitKbps == 0 ? '' : '${c.uploadLimitKbps}',
                hint: t.video_setting_torrent_limit_hint,
                subtitle: _lanLimitHelper(c),
                onChanged: (String v) => _commit(
                  (QbConnectionConfig c) =>
                      c.copyWith(uploadLimitKbps: _nonNegInt(v)),
                ),
              ),
              _numRow(
                id: 'downloads.video_setting_torrent_seed_time_limit',
                label: t.video_setting_torrent_seed_time_limit,
                initial: c.seedTimeLimitMinutes == 0
                    ? ''
                    : '${c.seedTimeLimitMinutes}',
                subtitle: t.video_setting_torrent_seed_time_hint,
                onChanged: (String v) => _commit(
                  (QbConnectionConfig c) =>
                      c.copyWith(seedTimeLimitMinutes: _nonNegInt(v)),
                ),
              ),
              _numRow(
                id: 'downloads.video_setting_torrent_seed_ratio_limit',
                label: t.video_setting_torrent_seed_ratio_limit,
                initial: c.seedRatioLimit == 0 ? '' : '${c.seedRatioLimit}',
                subtitle: t.video_setting_torrent_seed_ratio_lifetime_hint,
                decimal: true,
                onChanged: (String v) => _commit(
                  (QbConnectionConfig c) =>
                      c.copyWith(seedRatioLimit: _nonNegDouble(v)),
                ),
              ),
            ],
          ],
        ),
      ],

      if (trackers)
        _group(
          key: 'downloads.group.trackers',
          title: t.download_tracker_section,
          footer: t.download_tracker_auto_add_hint,
          rows: <Widget>[
            _switch(
              id: 'downloads.download_tracker_auto_add',
              label: t.download_tracker_auto_add,
              value: c.autoAddTrackerSubscription,
              onChanged: (bool value) => _commit(
                (QbConnectionConfig c) =>
                    c.copyWith(autoAddTrackerSubscription: value),
              ),
            ),
            _inputRow(
              id: 'downloads.download_tracker_url',
              label: t.download_tracker_url,
              controller: _trackerUrlCtrl,
              keyboard: TextInputType.url,
              onChanged: (String value) => _commit(
                (QbConnectionConfig c) =>
                    c.copyWith(trackerSubscriptionUrl: value.trim()),
              ),
            ),
            _actionRow(
              id: 'downloads.tracker_refresh',
              title: t.download_tracker_refresh,
              subtitle: _trackerStatus,
              busy: _fetchingTrackers,
              onTap: _refreshTrackers,
            ),
            if (_trackerFetchError == null && _trackerPreview.isNotEmpty)
              _trackerListRow(theme),
          ],
        ),

      if (advanced) ...<Widget>[
        // 分类（两后端通用）。清空时存储侧兜底 'fushi'，失焦回填生效值
        // （见 [_onCategoryFocusChanged]），所见即所得。
        _group(
          key: 'downloads.group.engine',
          rows: <Widget>[
            _inputRow(
              id: 'downloads.video_setting_qb_category',
              label: t.video_setting_qb_category,
              subtitle: t.video_setting_qb_category_hint,
              controller: _categoryCtrl,
              focusNode: _categoryFocus,
              onChanged: (String v) => _commit(
                (QbConnectionConfig c) =>
                    c.copyWith(category: v.trim().isEmpty ? 'fushi' : v.trim()),
              ),
            ),
            if (isEmbedded) ...<Widget>[
              _numRow(
                id: 'downloads.video_setting_torrent_max_connections',
                label: t.video_setting_torrent_max_connections,
                initial: c.maxConnections == 0 ? '' : '${c.maxConnections}',
                hint: t.video_setting_torrent_connections_hint,
                onChanged: (String v) => _commit(
                  (QbConnectionConfig c) =>
                      c.copyWith(maxConnections: _nonNegInt(v)),
                ),
              ),
              _numRow(
                id: 'downloads.video_setting_torrent_memory_limit',
                label: t.video_setting_torrent_memory_limit,
                initial: c.memoryLimitMb == 0 ? '' : '${c.memoryLimitMb}',
                subtitle: t.video_setting_torrent_memory_hint,
                onChanged: (String v) => _commit(
                  (QbConnectionConfig c) =>
                      c.copyWith(memoryLimitMb: _nonNegInt(v)),
                ),
              ),
            ],
          ],
        ),
        if (isEmbedded) ...<Widget>[
          // ---- 会话设置（抄 qB 关键项）----
          _group(
            key: 'downloads.group.session',
            title: t.video_setting_torrent_section_session,
            rows: <Widget>[
              _numRow(
                id: 'downloads.video_setting_torrent_listen_port',
                label: t.video_setting_torrent_listen_port,
                initial: c.listenPort == 0 ? '' : '${c.listenPort}',
                hint: t.video_setting_torrent_listen_port_hint,
                onChanged: (String v) => _commit(
                  (QbConnectionConfig c) =>
                      c.copyWith(listenPort: _nonNegInt(v)),
                ),
              ),
              _switch(
                id: 'downloads.video_setting_torrent_dht',
                label: t.video_setting_torrent_dht,
                value: c.enableDht,
                onChanged: (bool v) =>
                    _commit((QbConnectionConfig c) => c.copyWith(enableDht: v)),
              ),
              _switch(
                id: 'downloads.video_setting_torrent_lsd',
                label: t.video_setting_torrent_lsd,
                value: c.enableLsd,
                onChanged: (bool v) =>
                    _commit((QbConnectionConfig c) => c.copyWith(enableLsd: v)),
              ),
              _switch(
                id: 'downloads.video_setting_torrent_upnp',
                label: t.video_setting_torrent_upnp,
                value: c.enableUpnp,
                onChanged: (bool v) => _commit(
                  (QbConnectionConfig c) => c.copyWith(enableUpnp: v),
                ),
              ),
              _switch(
                id: 'downloads.video_setting_torrent_natpmp',
                label: t.video_setting_torrent_natpmp,
                value: c.enableNatpmp,
                onChanged: (bool v) => _commit(
                  (QbConnectionConfig c) => c.copyWith(enableNatpmp: v),
                ),
              ),
              _switch(
                id: 'downloads.video_setting_torrent_anonymous',
                label: t.video_setting_torrent_anonymous,
                value: c.anonymousMode,
                onChanged: (bool v) => _commit(
                  (QbConnectionConfig c) => c.copyWith(anonymousMode: v),
                ),
              ),
              // 三个短选项：分段控件（MD3 行右侧紧凑分段 / Apple 液态玻璃分段），
              // 放不下时共享判据自动退回弹出菜单。
              SettingsSearchTarget(
                key: const ValueKey<String>('downloads.encryption'),
                id: 'downloads.encryption',
                child: AdaptiveSettingsSegmentedRow<int>(
                  title: t.settings_downloads_encryption_title,
                  segments: <ButtonSegment<int>>[
                    ButtonSegment<int>(
                      value: QbConnectionConfig.encryptionPrefer,
                      label: Text(t.video_setting_torrent_encryption_prefer),
                    ),
                    ButtonSegment<int>(
                      value: QbConnectionConfig.encryptionForced,
                      label: Text(t.video_setting_torrent_encryption_forced),
                    ),
                    ButtonSegment<int>(
                      value: QbConnectionConfig.encryptionDisabled,
                      label: Text(t.video_setting_torrent_encryption_disabled),
                    ),
                  ],
                  selected: c.encryptionMode,
                  onChanged: (int mode) => _commit(
                    (QbConnectionConfig c) => c.copyWith(encryptionMode: mode),
                  ),
                ),
              ),
            ],
          ),
          // ---- 队列（同时活动的任务 / 上传槽）----
          _group(
            key: 'downloads.group.queue',
            rows: <Widget>[
              _numRow(
                id: 'downloads.video_setting_torrent_active_downloads',
                label: t.video_setting_torrent_active_downloads,
                initial: c.maxActiveDownloads == 0
                    ? ''
                    : '${c.maxActiveDownloads}',
                hint: t.video_setting_torrent_zero_default,
                onChanged: (String v) => _commit(
                  (QbConnectionConfig c) =>
                      c.copyWith(maxActiveDownloads: _nonNegInt(v)),
                ),
              ),
              _numRow(
                id: 'downloads.video_setting_torrent_active_seeds',
                label: t.video_setting_torrent_active_seeds,
                initial: c.maxActiveSeeds == 0 ? '' : '${c.maxActiveSeeds}',
                hint: t.video_setting_torrent_zero_default,
                onChanged: (String v) => _commit(
                  (QbConnectionConfig c) =>
                      c.copyWith(maxActiveSeeds: _nonNegInt(v)),
                ),
              ),
              _numRow(
                id: 'downloads.video_setting_torrent_upload_slots',
                label: t.video_setting_torrent_upload_slots,
                initial: c.maxUploadSlots == 0 ? '' : '${c.maxUploadSlots}',
                hint: t.video_setting_torrent_zero_default,
                onChanged: (String v) => _commit(
                  (QbConnectionConfig c) =>
                      c.copyWith(maxUploadSlots: _nonNegInt(v)),
                ),
              ),
            ],
          ),
          // ---- 反吸血（抄 qBittorrent-ClientBlocker）----
          _group(
            key: 'downloads.group.antileech',
            title: t.video_setting_torrent_section_antileech,
            rows: <Widget>[
              _switch(
                id: 'downloads.video_setting_torrent_antileech',
                label: t.video_setting_torrent_antileech,
                value: c.antiLeechEnabled,
                onChanged: (bool v) => _commit(
                  (QbConnectionConfig c) => c.copyWith(antiLeechEnabled: v),
                ),
              ),
              if (c.antiLeechEnabled) ...<Widget>[
                _switch(
                  id: 'downloads.video_setting_torrent_ban_progress_cheat',
                  label: t.video_setting_torrent_ban_progress_cheat,
                  value: c.banProgressCheat,
                  onChanged: (bool v) => _commit(
                    (QbConnectionConfig c) => c.copyWith(banProgressCheat: v),
                  ),
                ),
                _switch(
                  id: 'downloads.video_setting_torrent_ban_relative_cheat',
                  label: t.video_setting_torrent_ban_relative_cheat,
                  value: c.banRelativeProgressCheat,
                  onChanged: (bool v) => _commit(
                    (QbConnectionConfig c) =>
                        c.copyWith(banRelativeProgressCheat: v),
                  ),
                ),
                _numRow(
                  id: 'downloads.video_setting_torrent_max_ip_ports',
                  label: t.video_setting_torrent_max_ip_ports,
                  initial: c.maxIpPortCount == 0 ? '' : '${c.maxIpPortCount}',
                  hint: t.video_setting_torrent_zero_off,
                  onChanged: (String v) => _commit(
                    (QbConnectionConfig c) =>
                        c.copyWith(maxIpPortCount: _nonNegInt(v)),
                  ),
                ),
                _numRow(
                  id: 'downloads.video_setting_torrent_ban_time',
                  label: t.video_setting_torrent_ban_time,
                  initial: c.banTimeMinutes == 0 ? '' : '${c.banTimeMinutes}',
                  hint: t.video_setting_torrent_ban_time_hint,
                  onChanged: (String v) => _commit(
                    (QbConnectionConfig c) =>
                        c.copyWith(banTimeMinutes: _nonNegInt(v)),
                  ),
                ),
                if (c.uploadEnabled) ...<Widget>[
                  _switch(
                    id: 'downloads.video_setting_torrent_ip_blocklist',
                    label: t.video_setting_torrent_ip_blocklist,
                    subtitle: t.video_setting_torrent_ip_blocklist_hint,
                    value: c.uploadBlocklistEnabled,
                    onChanged: (bool v) => _commit(
                      (QbConnectionConfig c) =>
                          c.copyWith(uploadBlocklistEnabled: v),
                    ),
                  ),
                  if (c.uploadBlocklistEnabled)
                    _inputRow(
                      id: 'downloads.video_setting_torrent_ip_blocklist_url',
                      label: t.video_setting_torrent_ip_blocklist_url,
                      initial: c.uploadBlocklistUrl,
                      keyboard: TextInputType.url,
                      onChanged: (String v) => _commit(
                        (QbConnectionConfig c) =>
                            c.copyWith(uploadBlocklistUrl: v.trim()),
                      ),
                    ),
                ],
              ],
            ],
          ),
        ],
      ],
    ];
    // 宽度规则（BUG-1858，用户 2026-08-25 拍板）：分组吃满宿主给的内容宽度，
    // 行与输入框的左右基线由分组行自己承接（与其它设置分类同一条），本组件不再
    // 额外缩进或限宽。宿主（设置详情页 / 浏览 › 下载设置页）负责页边距。
    return SizedBox(
      key: const ValueKey<String>('torrent-settings-content'),
      width: double.infinity,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: groups,
      ),
    );
  }
}
