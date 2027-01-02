// GENERATED-NOTE: extracted from sync_settings_schema.dart (TODO-585).
part of '../sync_settings_schema.dart';

// Fushi P2P interconnect: client config, host server mode, LAN discovery.
// Shares the parent library's imports + private scope (_syncSettings / _showSnackBar / _SyncSettingsState); moved verbatim.

/// 互联状态色块（M3E tonal 胶囊）：成功 = tertiary、进行中 = primary、错误 =
/// error、中性 = secondary。Apple 设计系统走 [fushiCardToneColors] 的淡染底；
/// 墨水屏描边无底。换色走 effects 弹簧（不过冲）。
class _InterconnectStatusPill extends StatelessWidget {
  const _InterconnectStatusPill({
    required this.icon,
    required this.label,
    this.tone = FushiCardTone.secondary,
  });

  final IconData icon;
  final String label;
  final FushiCardTone tone;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    final FushiCardColors colors =
        fushiCardToneColors(context, tone) ??
        FushiCardColors(
          container: cs.secondaryContainer,
          onContainer: cs.onSecondaryContainer,
        );
    final Color fg = eink
        ? cs.onSurface
        : (colors.onContainer ?? cs.onSecondaryContainer);
    final FushiSpringSpec effects = context.fushiMotion.effectsDefault;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: AnimatedContainer(
        duration: effects.duration,
        curve: effects.curve,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: ShapeDecoration(
          color: eink ? cs.surface : colors.container,
          shape: StadiumBorder(
            side: eink ? BorderSide(color: cs.outline) : BorderSide.none,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            FushiIcon(icon, size: 16, color: fg),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: context.fushiType.labelLargeEmphasized.copyWith(
                  color: fg,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 互联自绘块里的内联提示（空列表 / 角色锁 / 扫描失败）：M3E tonal 小色块 +
/// 语义图标，取代一行裸 bodySmall 灰字。
class _InterconnectInlineNotice extends StatelessWidget {
  const _InterconnectInlineNotice({
    required this.icon,
    required this.message,
    this.tone = FushiCardTone.neutral,
  });

  final IconData icon;
  final String message;
  final FushiCardTone tone;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final Color fg =
        fushiCardToneColors(context, tone)?.onContainer ?? cs.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: FushiCard(
        tone: tone,
        pressScale: false,
        borderRadius: FushiM3eShape.smallRadius,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: <Widget>[
            FushiIcon(icon, size: 18, color: fg),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: context.fushiType.bodyMedium.copyWith(color: fg),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 主机监听端口被其他程序占用时的常驻冲突卡片：与露出的端口输入框配合，打破
/// 「端口被占 → 开关弹回关闭 → 端口框隐藏 → 改不了端口」的死循环。
class _InterconnectPortConflictBanner extends StatelessWidget {
  const _InterconnectPortConflictBanner({
    required this.port,
    required this.busy,
    required this.onPickFreePort,
  });

  final int port;
  final bool busy;
  final VoidCallback onPickFreePort;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final Color fg =
        fushiCardToneColors(context, FushiCardTone.error)?.onContainer ??
        cs.onErrorContainer;
    return FushiCard(
      tone: FushiCardTone.error,
      pressScale: false,
      borderRadius: FushiM3eShape.smallRadius,
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: FushiIcon(FushiIcons.warning, size: 18, color: fg),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  t.sync_server_port_in_use(port: port),
                  style: context.fushiType.bodyMedium.copyWith(color: fg),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: FushiFilledButton.tonal(
              onPressed: busy ? null : onPickFreePort,
              busy: busy,
              child: Text(t.sync_server_port_pick_free_action),
            ),
          ),
        ],
      ),
    );
  }
}

/// Windows 防火墙显式入站 Block 规则告警卡片（反馈 AykJlGhUea）。
class _WindowsFirewallBlockedBanner extends StatelessWidget {
  const _WindowsFirewallBlockedBanner(this.result);
  final WindowsFirewallCheckResult result;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final Color fg =
        fushiCardToneColors(context, FushiCardTone.error)?.onContainer ??
        cs.onErrorContainer;
    return FushiCard(
      tone: FushiCardTone.error,
      pressScale: false,
      borderRadius: FushiM3eShape.smallRadius,
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: FushiIcon(FushiIcons.warning, size: 18, color: fg),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      t.sync_server_firewall_check_title,
                      style: context.fushiType.titleSmall.copyWith(color: fg),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      t.sync_server_firewall_check_desc,
                      style: context.fushiType.bodySmall.copyWith(color: fg),
                    ),
                    for (final WindowsFirewallRuleEntry rule in result.rules)
                      Text(
                        rule.description,
                        style: context.fushiType.bodySmall.copyWith(color: fg),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 令牌 / 证书指纹 / 地址这类要逐字核对的长串：等宽数字卡（M3E tonal 色块 +
/// 可选中文本）。[large] 用 titleMedium Emphasized 字阶，给 host 令牌这种用户
/// 要照着输的值。
class _InterconnectSecretCard extends StatelessWidget {
  const _InterconnectSecretCard({
    required this.text,
    this.tone = FushiCardTone.secondary,
    this.large = false,
  });

  final String text;
  final FushiCardTone tone;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final FushiTypography type = context.fushiType;
    final TextStyle base = large
        ? type.titleMediumEmphasized
        : type.bodyMediumEmphasized;
    final Color? fg = fushiCardToneColors(context, tone)?.onContainer;
    return FushiCard(
      tone: tone,
      pressScale: false,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: FushiSelectableText(
        text,
        style: base.tabular.copyWith(fontFamily: 'monospace', color: fg),
      ),
    );
  }
}

// ── Fushi server config widget (connect to another Fushi instance) ───

class _FushiServerConfigWidget extends StatefulWidget {
  const _FushiServerConfigWidget({required this.settingsContext});
  final SettingsContext settingsContext;

  @override
  State<_FushiServerConfigWidget> createState() =>
      _FushiServerConfigWidgetState();
}

/// 53NT7G_tSO：已配对地址行把全部动作平铺在行尾所需的最小宽度。更窄时（手机竖屏）
/// 次要动作挪到地址下方，免得标题被挤成 0 宽。行尾五个控件约 260dp，再给地址
/// 留出能认出主机的宽度。
const double _kInterconnectPeerRowWideMinWidth = 520;

class _FushiServerConfigWidgetState extends State<_FushiServerConfigWidget>
    with
        _PairingV2FlowMixin<_FushiServerConfigWidget>,
        StateResourceScope<_FushiServerConfigWidget> {
  @override
  SettingsContext get _pairSettingsContext => widget.settingsContext;

  @override
  void _setPairV2Busy(bool active) {
    if (mounted) setState(() => _pairingManual = active);
  }

  late final TextEditingController _tokenController;
  late final FocusNode _tokenFocus;
  List<FushiClientUrl> _urls = <FushiClientUrl>[];

  /// [_urls] 的身份账本（[HostIdentity.of]）。
  HostIdentityBook<FushiClientUrl> get _book =>
      HostIdentityBook<FushiClientUrl>(_urls);
  // url -> last test-connection result (null = not tested this session).
  final Map<String, bool> _reachable = <String, bool>{};
  // 53NT7G_tSO：url -> 上一次测试失败的**原因**（凭据被拒 / 证书未记录 / 超时 / 连不上）。
  // 只给 ✗ 不给原因时，用户分不出「token 不对」和「地址不通」，只能瞎试。
  final Map<String, String> _failureReason = <String, String>{};
  bool _isTesting = false;
  bool _loaded = false;

  /// 每台 host 的服务器词典目录摘要（托管本数 / 上次刷新），配对行下的查词设置用。
  Map<String, InterconnectHostDictionarySummary> _dictionarySummaries =
      const <String, InterconnectHostDictionarySummary>{};

  /// 正在刷新服务器词典目录的 host。
  final Set<String> _refreshingDictionaryHosts = <String>{};
  // BUG-1562：「已连接 ✓」那一行的判据是 token 非空，而 token 活在
  // [_tokenController] 里。build 直接读 controller.text 却没人监听它 —— 手贴/清空
  // token（[_saveToken] 只落库不 setState）后本行状态原地不动，直到别的原因触发
  // 重建。改为把「有没有 token」提成 State 字段，由 controller 监听驱动。
  bool _tokenPresent = false;
  // TODO-963 M2: a manual-IP pairing handshake is in flight (drives a busy
  // indicator + blocks concurrent add/edit while the host approval dialog runs).
  bool _pairingManual = false;

  SyncRepository get _repo =>
      SyncRepository(widget.settingsContext.appModel.database);

  @override
  void initState() {
    super.initState();
    _tokenController = TextEditingController();
    _tokenController.addListener(_onTokenTextChanged);
    _tokenFocus = FocusNode();
    listenTo(
      _syncSettings(widget.settingsContext).clientConfigRevision,
      _onClientConfigRevision,
    );
    // 后台地址学习也会写候选列表：跟着真值重载，免得下次编辑把学到的地址整份覆盖。
    listenTo(SyncRepository.fushiClientUrlsRevision, _onClientConfigRevision);
    // 服务器词典目录刷新后更新「可用词典 / 上次刷新」。
    listenTo(
      RemoteDictionaryCatalogService.catalogRevision,
      _onDictionaryCatalogRevision,
    );
    // Rebuild when the server-enabled flag flips so "add connection" re-gates.
    listenTo(
      _syncSettings(widget.settingsContext).roleRevision,
      _onRoleRevision,
    );
    // 首载起跑就撤不回来（只认 mounted），放在同步装配全部完成之后（BUG-5604）。
    _load();
  }

  @override
  void dispose() {
    _tokenFocus.dispose();
    _tokenController.removeListener(_onTokenTextChanged);
    _tokenController.dispose();
    super.dispose();
  }

  void _onRoleRevision() {
    if (mounted) setState(() {});
  }

  /// token 文本变化 → 只在「有/没有」翻面时重建（BUG-1562）。逐字符 setState 没有
  /// 意义，而 [_load] / [_reloadFromStore] 在自己的 setState 里已同步过
  /// [_tokenPresent]，所以那两条路径进到这里时值相同、直接 no-op，不会嵌套 setState。
  void _onTokenTextChanged() {
    final bool present = _credentialPresent;
    if (present == _tokenPresent || !mounted) return;
    setState(() => _tokenPresent = present);
  }

  /// 「已连接」的判据：输入框里有凭据，或配对列表里有地址带着行内凭据（各行凭据不同
  /// 时输入框为空，但照样是已配对）。
  bool get _credentialPresent =>
      _tokenController.text.trim().isNotEmpty ||
      _urls.any((FushiClientUrl u) => interconnectTokenFor(u) != null);

  Future<void> _load() async {
    final List<FushiClientUrl> urls = await _repo.getFushiClientUrls();
    if (!mounted) return;
    setState(() {
      _urls = urls;
      _tokenController.text = interconnectSharedToken(urls) ?? '';
      _tokenPresent = _credentialPresent;
      _loaded = true;
    });
    _syncSettings(
      widget.settingsContext,
    ).setHasClientConnection(urls.isNotEmpty);
    await _loadDictionarySummaries();
  }

  void _onClientConfigRevision() {
    unawaited(_reloadFromStore());
  }

  void _onDictionaryCatalogRevision() {
    unawaited(_loadDictionarySummaries());
  }

  Future<void> _loadDictionarySummaries() async {
    final Map<String, InterconnectHostDictionarySummary> summaries;
    try {
      summaries = await loadInterconnectHostDictionarySummaries(
        widget.settingsContext.appModel.database,
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('SyncConfig.dictionarySummaries', e, stack);
      return;
    }
    if (!mounted) return;
    setState(() => _dictionarySummaries = summaries);
  }

  /// 「用这台服务器查词典」：同一台 host 的全部地址一起改（经 [_mutateUrls] 串行写，
  /// [applyInterconnectHostLookupIntent]）。这是远端词典查词唯一的开关；词典仓库与
  /// 目录服务跟随配对列表广播，各自重算参与查词的 host（总闸随之派生）。
  Future<void> _setHostLookupEnabled(String hostId, bool enabled) async {
    await applyInterconnectHostLookupIntent(
      hostId: hostId,
      enabled: enabled,

      mutateUrls: _mutateUrls,
    );
    if (mounted) setState(() {});
  }

  Future<void> _refreshHostDictionaries(String hostId) async {
    final RemoteDictionaryCatalogService? catalog =
        widget.settingsContext.appModel.remoteDictionaryCatalog;
    if (catalog == null || _refreshingDictionaryHosts.contains(hostId)) return;
    setState(() => _refreshingDictionaryHosts.add(hostId));
    try {
      await catalog.refreshHost(hostId);
    } catch (e, stack) {
      ErrorLogService.instance.log('SyncConfig.refreshDictionaries', e, stack);
    } finally {
      if (mounted) {
        setState(() => _refreshingDictionaryHosts.remove(hostId));
      }
    }
    await _loadDictionarySummaries();
  }

  /// 解除配对后：这台 host 在本机还留着服务器词典设置（目录行的排序 / 开关）时，
  /// 问要不要一起忘掉。默认保留——重新配对时原样恢复。
  Future<void> _offerForgetHostDictionaries(String hostId, String name) async {
    if (!_dictionarySummaries.containsKey(hostId) || !mounted) return;
    final bool forget = await showFushiConfirmDialog(
      context: context,
      title: t.interconnect_unpair_forget_dictionaries,
      message: t.interconnect_unpair_forget_dictionaries_desc(name: name),
      confirmLabel: t.dictionary_server_forget,
      cancelLabel: t.cancel,
      icon: FushiIcons.dictionary,
      destructive: true,
    );
    if (!forget || !mounted) return;
    try {
      await widget.settingsContext.appModel.dictRepo.forgetRemoteDictionaryHost(
        hostId,
      );
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('SyncConfig.forgetDictionaries', e, stack);
    }
    await _loadDictionarySummaries();
  }

  /// Reload the persisted client config after an external mutation (LAN
  /// pairing). The URL list always reloads; the token field only reloads when
  /// it has no focus, so we never clobber text the user is actively typing.
  Future<void> _reloadFromStore() async {
    final List<FushiClientUrl> urls = await _repo.getFushiClientUrls();
    if (!mounted) return;
    setState(() {
      _urls = urls;
      if (!_tokenFocus.hasFocus) {
        _tokenController.text = interconnectSharedToken(urls) ?? '';
      }
      _tokenPresent = _credentialPresent;
    });
    _syncSettings(widget.settingsContext)
      // 按 host 计数：同一台机器的多条地址（LAN / IPv6 / 组网）只算一台。
      ..peerCount = interconnectPeerRepresentatives(_book).length
      ..setHasClientConnection(urls.isNotEmpty);
  }

  /// 扫码或粘贴链接 → 共享的链接配对流程。列表由候选列表变更广播自动重载。
  Future<void> _pairFromLink({required bool scan}) async {
    final FushiPairLink? link = scan
        ? await scanInterconnectPairQr(context)
        : await promptInterconnectPairLinkPaste(context);
    if (link == null || !mounted) return;
    setState(() => _pairingManual = true);
    try {
      final bool paired = await runInterconnectLinkPairingFlow(
        context,
        widget.settingsContext.appModel,
        link,
      );
      if (paired) _syncSettings(widget.settingsContext).reloadClientConfig();
    } finally {
      if (mounted) setState(() => _pairingManual = false);
    }
  }

  /// 把某台已配对 host 的地址（不含票据）写进 NFC 贴纸。多台时让用户挑。
  Future<void> _writeNfcSticker() async {
    final HostIdentityBook<FushiClientUrl> book = _book;
    final List<FushiClientUrl> hosts = interconnectPeerRepresentatives(book)
        .where((FushiClientUrl u) => book.identityOf(u) is HostIdIdentity)
        .toList(growable: false);
    if (hosts.isEmpty) return;
    FushiClientUrl? host = hosts.length == 1 ? hosts.single : null;
    host ??= await showAppDialog<FushiClientUrl>(
      context: context,
      builder: (BuildContext ctx) => FushiSimpleDialog(
        title: Text(t.sync_pair_nfc_write),
        children: <Widget>[
          for (final FushiClientUrl h in hosts)
            FushiSimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, h),
              child: Text(h.deviceName ?? h.url),
            ),
        ],
      ),
    );
    if (host == null || !mounted) return;
    final FushiPairLink? link = interconnectStickerLinkFor(book, host);
    if (link == null) return;
    await writeInterconnectPairNfcTag(context, link);
  }

  /// 地址行副标题：连通性测试结果；`p2p://` 地址另挂隧道路径（直连 / 中继）。
  /// [address] 非 null 时（标题已是设备名）把 URL 放在副标题首行，同一台 host 的
  /// 多条地址靠它区分；[note] 是同 host 多地址的位置注记（BUG-4691），排在地址下面。
  Widget? _urlRowSubtitle(
    ThemeData theme,
    String url,
    bool? ok, {
    String? address,
    String? note,
  }) {
    final Widget? addressLine = address == null
        ? null
        : Text(
            address,
            key: ValueKey<String>('interconnect-peer-url-$url'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          );
    // M3E tonal 状态色块：成功 tertiary（Apple 落系统绿淡染）、失败 error。
    final Widget? reach = ok == null
        ? null
        : Padding(
            padding: const EdgeInsets.only(top: 4),
            child: _InterconnectStatusPill(
              icon: ok ? FushiIcons.success : FushiIcons.error,
              label: ok ? t.sync_connection_success : t.sync_connection_failed,
              tone: ok ? FushiCardTone.tertiary : FushiCardTone.error,
            ),
          );
    final String? reason = ok == false ? _failureReason[url] : null;
    final Widget? why = reason == null
        ? null
        : Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              reason,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          );
    final bool p2p = parseInterconnectP2pUrl(url) != null;
    final Widget? noteLine = note == null
        ? null
        : Text(
            note,
            key: ValueKey<String>('interconnect-peer-address-note-$url'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          );
    if (!p2p && why == null && addressLine == null && noteLine == null) {
      return reach;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        ?addressLine,
        ?noteLine,
        ?reach,
        ?why,
        if (p2p) InterconnectP2pPathBadge(url: url),
      ],
    );
  }

  /// 所有列表改动的唯一入口。[transform] 作用在**库里最新的**列表上（经
  /// [SyncRepository.updateFushiClientUrls] 与后台地址学习、链接配对串行），而不是
  /// 本页手里的快照——弹窗 / 拖动期间学习器插进来的 learned 条目不会被覆盖掉。
  /// 因此变换一律按 URL / hostId 定位，不按下标。结果以库为准回写 [_urls]。
  Future<void> _mutateUrls(
    List<FushiClientUrl> Function(List<FushiClientUrl> current) transform,
  ) async {
    final List<FushiClientUrl> stored = await _repo.updateFushiClientUrls(
      transform,
    );
    if (!mounted) return;
    setState(() {
      _urls = stored;
      // BUG-1693：连通性结果按 URL 键控，URL 集合一变（删除/改址）就把不再对应任何
      // 列表行的结果清掉——否则删掉再重加同一地址会立刻显示上一轮的 ✓/✗（陈旧结果
      // 冒充新测）。收在这里：所有 URL 变更都必经本方法。
      _reachable.removeWhere(
        (String url, bool _) => !stored.any((FushiClientUrl u) => u.url == url),
      );
      _failureReason.removeWhere(
        (String url, String _) =>
            !stored.any((FushiClientUrl u) => u.url == url),
      );
    });
    // Keep the role lock honest: deleting the last URL must release the server
    // toggle; adding one must lock it. Every URL mutation routes through here.
    // 主页「配对与设备」入口行的已配对数也从这里刷新（C2）。
    _syncSettings(widget.settingsContext)
      ..peerCount = interconnectPeerRepresentatives(_book).length
      ..setHasClientConnection(stored.isNotEmpty);
  }

  Future<void> _saveToken() async {
    try {
      final String token = _tokenController.text.trim();
      // BUG-1550：手贴 token 是用户的显式覆盖动作，写到每一行（压过各行原有的
      // per-peer token；v185 起没有全局回落键）。
      await _repo.applyManualFushiClientToken(token.isEmpty ? null : token);
    } catch (e, stack) {
      ErrorLogService.instance.log('SyncConfig.saveFushiToken', e, stack);
    }
  }

  /// Add a new address, or edit the one at [index]. Reuses the URL field
  /// labels/actions that already exist in i18n (no new keys).
  Future<void> _addOrEditUrl({int? index}) async {
    // 记 URL 不记下标：弹窗是个 async gap，期间后台地址学习可能往列表里插条目，
    // 下标会指向另一行（审查问题 9）。关窗后按 URL 重新定位。
    final String? editingUrl = index != null ? _urls[index].url : null;
    final String? result = await showAppDialog<String>(
      context: context,
      builder: (BuildContext _) => _InterconnectTextPromptDialog(
        title: 'URL',
        leadingIcon: FushiIcons.link,
        initialText: editingUrl ?? '',
        labelText: 'URL',
        hintText: 'http://192.168.1.100:38765',
        keyboardType: TextInputType.url,
        confirmLabel: t.dialog_ok,
      ),
    );
    // BUG-1562：弹窗是个 async gap，期间宿主 section 可能被门控藏掉（关互联总开关
    // → interconnectActive 变 false → 本 widget dispose）。下面就要 setState，
    // 没有这道守卫就是 dispose 后 setState 崩溃。同文件 [_load]/[_reloadFromStore]
    // 是现成范式。
    if (!mounted) return;
    if (result == null || result.isEmpty) return;
    final FushiInterconnectManualAddress address;
    try {
      address = parseFushiInterconnectManualAddress(result);
    } catch (e, stack) {
      // BUG-1741：这里根本没发起过连接——normalize 只是解析字符串。说「连接失败」
      // 会把用户支去查网络/防火墙，而真正要改的是他刚敲错的那行地址。
      ErrorLogService.instance.log('SyncConfig.addFushiUrl', e, stack);
      if (mounted) _showSnackBar(context, t.sync_pair_invalid_url);
      return;
    }
    final String normalizedResult = address.url;

    // BUG-5519：新增的地址没写 scheme 时，`http://` 只是占位，不是对端的事实。
    // 先探明对端讲 https 还是 http，再按探明的 scheme 落库 + 配对。
    final List<FushiPairingCandidate>? schemelessCandidates = editingUrl == null
        ? fushiInterconnectManualPairingCandidates(address)
        : null;
    if (schemelessCandidates != null) {
      await _attemptSchemelessManualPair(schemelessCandidates);
      return;
    }

    // BUG-987：add 模式（index==null）一律触发配对，与「是否新增列表条目」解耦。旧实现
    // 只在 added==true 时配对，导致「重加一个列表里已存在的地址」被去重守卫吞成 added=false
    // → 不再发起配对 → 点「添加」毫无反应。去重只应防列表出现重复条目，不该拦住重新配对
    // （尤其首次配对失败后用户想靠再点「添加」重试）。
    final bool shouldPair = editingUrl == null;
    if (editingUrl != null &&
        !_urls.any((FushiClientUrl u) => u.url == editingUrl)) {
      return; // 那一行已被删 / 被学习替换。
    }
    await _mutateUrls((List<FushiClientUrl> current) {
      final List<FushiClientUrl> copy = <FushiClientUrl>[...current];
      if (editingUrl == null) {
        // 新地址才加进列表（去重防重复条目）；已存在则不重复加，但仍会在下方发起配对。
        if (!copy.any((FushiClientUrl u) => u.url == normalizedResult)) {
          copy.add(FushiClientUrl(url: normalizedResult));
        }
        return copy;
      }
      // BUG-1557：改指另一台机器时清掉旧指纹（与 CLI 共用同一变换）。
      return editInterconnectClientUrl(current, editingUrl, normalizedResult);
    });

    // TODO-963 M2: 新增/重加地址后走「探测 → 配对」。手动输入 IP 也能发起配对（不再只挂
    // mDNS 发现设备）：ping 探测可达 + 取指纹做 TOFU → 双确认 → pair/v2 → 自动落
    // token + 指纹（免手粘 token）。探测失败 / 非 Fushi 时静默保留地址（向后兼容：
    // 用户仍可手填 token）。
    if (shouldPair) {
      await _attemptManualPair(FushiClientUrl(url: normalizedResult));
    }
  }

  /// BUG-5519：不带 scheme 的手动地址——按 [candidates]（https 先、http 后）依次
  /// 探测，与 LAN 发现共用 [probeFushiPairingCandidates]；探明的那个 scheme 才
  /// 落库、才拿去配对。
  ///
  /// 旧实现把裸地址一律补成 `http://` 再探测。TLS host 只 `bindSecure`、不 bind
  /// 明文端口，明文 ping 打上去要么被立刻断开，要么（隔着容器 / NAT 端口转发时）
  /// 转发器不把断开传回来、一直挂到超时——后者让 UI 说「对端没在时限内应答」，
  /// 可网络和对端都好好的，真相只是 scheme 猜错了；落库的还是那条永远连不上的
  /// http:// 地址。https 先试：TLS host 一次握手就认出来，明文 host 对 TLS 握手
  /// 立刻回 400 / 断开，几乎零成本。
  Future<void> _attemptSchemelessManualPair(
    List<FushiPairingCandidate> candidates,
  ) async {
    // 与 [_attemptManualPair] 同一把忙态锁（BUG-1562）：探测本身就是秒级往返。
    if (_pairingManual) return;
    _setPairV2Busy(true);
    try {
      final DiscoveredPairingProbeOutcome outcome =
          await probeFushiPairingCandidates(candidates);
      if (!mounted) return;
      final DiscoveredPairingProbeResult? probe = outcome.result;
      // 探测失败也落库（与写了 scheme 的手动路径一致：保留地址，用户仍可手填
      // token）。对端确证讲 TLS 时存 https 那条——存 http 就是存一条注定连不上的
      // 地址。
      final String saved = interconnectSchemelessSavedUrl(candidates, outcome);
      await _mutateUrls((List<FushiClientUrl> current) {
        if (current.any((FushiClientUrl u) => u.url == saved)) return current;
        return <FushiClientUrl>[...current, FushiClientUrl(url: saved)];
      });
      if (!mounted) return;
      if (probe == null) {
        // 失败原因按严重度取最重的一条（证书 > 超时 > 连不上 > 不是 Fushi）；
        // 地址已在上面落库，「已保存该地址」成立。
        _showSnackBar(
          context,
          _pingFailureMessage(outcome.failure, addressSaved: true),
        );
        return;
      }
      if (!probe.ping.supportsPairV2) {
        _showSnackBar(context, t.sync_pair_unavailable);
        return;
      }
      // https 端点的指纹由探测保证非空（TOFU 捕获，ping 回传优先）；http 为 null。
      await _runPairingV2(
        baseUrl: probe.baseUrl,
        fingerprint: probe.fingerprint,
        deviceName: probe.ping.deviceName,
        hostId: probe.ping.hostId,
      );
    } finally {
      _setPairV2Busy(false);
    }
  }

  /// TODO-963 M2: 手动 IP 配对编排（与 LAN 发现共用 [_runPairingV2]）。
  /// 流程：normalize URL → /api/ping 探测（https 先 TOFU 捕获指纹核对）→ host 支持
  /// v2 配对则双确认（确认身份 + 输 PIN）→ pair/v2 → 落 token + 指纹（TOFU 记录）。
  ///
  /// [row] 是地址列表里的那一行。点对点地址（`p2p://`）不能直接拨：先换成本地转发口
  /// 再探测 / 握手，落库、比指纹、判归属仍认列表里那一行的地址。
  Future<void> _attemptManualPair(FushiClientUrl row) async {
    // BUG-1562：忙态必须覆盖**全程**。此前 [_pairingManual] 只由 [_runPairingV2]
    // 内部置起，而它前面还有 TOFU 指纹捕获 + /api/ping 探测两次秒级网络往返；那段
    // 窗口里「添加」和各行「重新配对」按钮都还是亮的，用户多点几下就能并发跑起两条
    // 配对流程 —— 两条都会走到 [_onPairSuccess] 写 token，后写的覆盖先写的，最终
    // 落库的凭据可能不是最后成功那台的。入口先自查再置忙，两道一起才封得住窗口
    // （LAN 发现路径的 [_pairingUrl] 全程覆盖就是现成范式）。
    if (_pairingManual) return;
    _setPairV2Busy(true);
    try {
      final InterconnectPairTarget? target = await interconnectPairTargetOf(
        row,
      );
      if (!mounted) return;
      if (target == null) {
        _showSnackBar(context, t.interconnect_netcheck_failure_tunnel);
        return;
      }
      final String baseUrl = target.dialUrl;
      final Uri parsed = Uri.parse(baseUrl);
      final bool isHttps = parsed.scheme.toLowerCase() == 'https';
      final int port = parsed.hasPort ? parsed.port : (isHttps ? 443 : 80);

      // https 首连：先用一次性 TOFU 探测捕获 host 证书指纹（仅取指纹，不传数据）。
      String? capturedFingerprint;
      if (isHttps) {
        final FushiTofuOutcome tofu = await FushiTofuProbe.probeFingerprint(
          parsed.host,
          port,
        );
        if (!mounted) return;
        if (!tofu.speaksTls) {
          // BUG-1741：握手都没成，后面的 ping 必然也失败。此前这里不作分辨地
          // 一路走到「未找到 Fushi 设备」——而真相往往只是用户把 http host 写成了
          // https。分型后直接告诉他该改哪个字。
          _showSnackBar(context, _tofuFailureMessage(tofu.failure));
          return;
        }
        capturedFingerprint = tofu.fingerprint;
      }

      // /api/ping 探测：确认是 Fushi + 支持 v2 + 取展示名/指纹（https 用捕获指纹钉扎读）。
      final FushiPingOutcome outcome = await probeFushiPing(
        baseUrl,
        pinnedFingerprint: capturedFingerprint,
        timeout: target.probeTimeout,
      );
      if (!mounted) return;
      final FushiPingResult? ping = outcome.result;
      if (ping == null) {
        logFushiPingFailure(baseUrl, outcome);
        // BUG-1741：明文地址打不通时回头确认对端是不是 TLS-only。那不是「这里没有
        // 设备」，是「地址的 scheme 写错了」——两句话指向完全相反的排查方向，而旧
        // 实现把它们说成同一句。
        //
        // BUG-5519：超时也要回头确认。明文请求打在 TLS-only 端口上，直连时是立刻
        // 断开（unreachable），隔着端口转发时转发器可能不把断开传回来，客户端只能
        // 等到超时——同一个「scheme 写错了」，不能因为中间多了一跳就说成「对端没
        // 应答」。
        if (!isHttps &&
            (outcome.failure == FushiPingFailure.unreachable ||
                outcome.failure == FushiPingFailure.timeout)) {
          final FushiTofuOutcome tofu = await FushiTofuProbe.probeFingerprint(
            parsed.host,
            port,
          );
          if (!mounted) return;
          if (tofu.speaksTls) {
            _showSnackBar(context, t.sync_pair_peer_requires_https);
            return;
          }
        }
        // 手动路径：地址在 [_addOrEditUrl] 里已经 `_mutateUrls` 落库了，
        // 「已保存该地址」这句后半句成立。
        _showSnackBar(
          context,
          _pingFailureMessage(outcome.failure, addressSaved: true),
        );
        return;
      }
      if (!ping.supportsPairV2) {
        // 连上了、确实是 Fushi，只是版本太旧——与「找不到设备」是两回事。
        _showSnackBar(context, t.sync_pair_unavailable);
        return;
      }
      // https host 的钉扎指纹以 ping 回传为准（与捕获一致），明文 http 无指纹。
      final String? fingerprint = isHttps
          ? (ping.fingerprint ?? capturedFingerprint)
          : null;
      // https 必须有指纹才能继续（否则无法钉扎，拒绝裸 https）。
      if (isHttps && (fingerprint == null || fingerprint.isEmpty)) {
        // 语义就是「拿不到可钉扎的证书」，不是笼统的「配对失败」。
        _showSnackBar(context, t.sync_pair_tls_failed);
        return;
      }

      // 内层 [_runPairingV2] 自己也会置/清忙态；清完由本函数的 finally 兜底再清一次
      // （幂等），所以嵌套不会留下悬空忙态。
      await _runPairingV2(
        baseUrl: target.savedUrl,
        dialUrl: baseUrl,
        fingerprint: fingerprint,
        deviceName: ping.deviceName,
        hostId: ping.hostId,
      );
    } finally {
      _setPairV2Busy(false);
    }
  }

  Future<void> _toggleUrl(int index) async {
    final String url = _urls[index].url;
    // 启停一翻，上一轮测试结果就不再代表当前状态，清掉等下次测试。
    setState(() {
      _reachable.remove(url);
      _failureReason.remove(url);
    });
    await _mutateUrls(
      (List<FushiClientUrl> current) => <FushiClientUrl>[
        for (final FushiClientUrl u in current)
          // TODO-961 gap②：copyWith 保留指纹/展示名（对齐编辑路径）；裸构造会把已
          // TOFU 钉扎的 fingerprintSha256 静默清掉，回明文降级。
          u.url == url ? u.copyWith(enabled: !u.enabled) : u,
      ],
    );
  }

  /// 带 hostId 的条目删的是**那台 host**：同组其余地址都带着它的 token，只删一行
  /// 等于没解绑（剩下的照常同步，被删的 learned 地址 10 分钟内还会被学回来，
  /// 审查问题 8）。老条目（无 hostId）仍只删那一行，行为不变。
  ///
  /// 连带删掉不止一行时先确认：同一台 host 的地址在列表里是平铺的多行，不说清楚
  /// 用户只会看到「删一行、整片消失」。
  Future<void> _deleteUrl(int index) async {
    final String url = _urls[index].url;
    final HostIdentity? identity = _book.identityOf(_urls[index]);
    final String hostName =
        (_urls[index].deviceName?.trim().isNotEmpty ?? false)
        ? _urls[index].deviceName!.trim()
        : url;
    final int removed =
        _urls.length - withoutInterconnectHost(_urls, url: url).length;
    if (removed > 1) {
      final bool confirmed = await showFushiConfirmDialog(
        context: context,
        title: t.interconnect_peer_forget_title,
        message: t.interconnect_peer_forget_confirm(count: removed),
        confirmLabel: t.dialog_delete,
        cancelLabel: t.cancel,
        icon: FushiIcons.delete,
        destructive: true,
        nearTrigger: true,
      );
      if (!confirmed) return;
    }
    await _mutateUrls(
      (List<FushiClientUrl> current) =>
          withoutInterconnectHost(current, url: url),
    );
    // 这台 host 的地址删光了（真解除配对）才问服务器词典设置要不要一起忘掉。
    // 按身份（[HostIdentity] 的相等：hostId，或同一份配对凭据）判这台 host 还有没有地址。
    if (identity != null &&
        !_book.rows.any(
          (FushiClientUrl u) => _book.identityOf(u) == identity,
        )) {
      await _offerForgetHostDictionaries(identity.key, hostName);
    }
  }

  /// [newIndex] 是**最终下标**（FushiReorderableColumn 语义），不是 SDK
  /// `ReorderableListView` 的「移除前下标」——故这里没有 `newIndex--` 修正。
  /// 上/下移按钮同样按最终下标传（下移传 index+1）。
  ///
  /// 落库时按 URL 表达成「把 X 挪到 Y 前面」，在库里最新的列表上执行：期间被
  /// 学习器插入的条目保持原位，不会因为本页快照过期而丢失或乱序。
  Future<void> _reorderUrls(int oldIndex, int newIndex) async {
    if (oldIndex == newIndex) return;
    final List<FushiClientUrl> view = <FushiClientUrl>[..._urls];
    final FushiClientUrl moved = view.removeAt(oldIndex);
    view.insert(newIndex, moved);
    final String? beforeUrl = newIndex + 1 < view.length
        ? view[newIndex + 1].url
        : null;
    setState(() => _urls = view); // 拖动手感：先按本页顺序显示，再以库为准。
    await _mutateUrls(
      (List<FushiClientUrl> current) =>
          moveInterconnectUrlBefore(current, moved.url, beforeUrl),
    );
  }

  Future<void> _testAll() async {
    // BUG-1693：这里不再先调 [_saveToken]——它带着 BUG-1550 的显式覆盖语义
    // （把手贴凭据写进**全部地址行**、顶掉各行配对签发的 per-peer token），让「测试
    // 连接」变成一次静默的凭据改写。手动输入路径的 onChanged 已逐次落库，此处没有要补存的东西。
    if (_urls.isEmpty) {
      if (mounted) _showSnackBar(context, t.sync_connection_failed);
      return;
    }
    // 只测启用的行：停用的行不参与任何真实同步 / 请求，测它亮 ✓ 只会误导。
    final List<FushiClientUrl> targets = interconnectUrlsToTest(_urls);
    if (targets.isEmpty) {
      if (mounted) {
        _showSnackBar(context, t.interconnect_peer_test_none_enabled);
      }
      return;
    }
    setState(() => _isTesting = true);
    for (final FushiClientUrl u in targets) {
      // BUG-1693 / TODO-1330：凭据逐地址取、带钉扎指纹（与 CLI 共用）。
      final InterconnectUrlTestResult result = await testInterconnectClientUrl(
        u,
      );
      final bool ok = result.ok;
      final String? reason = result.reason;
      if (!mounted) return;
      setState(() {
        _reachable[u.url] = ok;
        if (ok || reason == null) {
          _failureReason.remove(u.url);
        } else {
          _failureReason[u.url] = reason;
        }
      });
    }
    if (mounted) setState(() => _isTesting = false);
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) return const SizedBox.shrink();
    final ThemeData theme = Theme.of(context);
    // 两种角色可以并存（拍板台 review-interconnect-role-single-source 选 B）：本机当主机时
    // 照样能配对、编辑、连出到别的 host，不再上锁。
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // 列表标题与下方 _LanDiscoveryWidget 的「局域网设备」同级对齐：section 标题
          // 「连接到其他设备」罩着两个 widget，此前本列表裸露无题，空列表时更是只剩一个
          // 孤零零的「添加」按钮，用户不知道这块是什么、该怎么连。
          Text(
            t.interconnect_peer_list_title,
            style: settingsInlineSubheadStyle(context),
          ),
          const SizedBox(height: 8),
          if (_urls.isEmpty)
            _InterconnectInlineNotice(
              icon: FushiIcons.devices,
              message: t.interconnect_peer_list_empty,
            ),
          if (_urls.isNotEmpty)
            // 自实现的 FushiReorderableColumn 而非 SDK ReorderableListView：
            // 整棵树活在 FushiAppUiScale 的 Transform.scale 之下，而 SDK 的
            // _DragItemProxy 用「全局坐标 − overlay 原点」纯平移、不认祖先缩放，
            // 「界面大小」非 100% 时拖拽浮层按 (1−s)×距离 漂移、缩小时一拖即飞出
            // 屏幕（BUG-778 同根因，当时只修了合集与词典两条链路，这里漏了）。
            // 本组件把浮层渲染在列表自身 Stack、指针经 globalToLocal 消掉祖先
            // 缩放，任意缩放系数下都精确跟手。原本就是 shrinkWrap +
            // NeverScrollableScrollPhysics（外层滚动），与本组件语义一致。
            // M3E 分段卡片：每台对端一格（首尾大圆角、行间 2px 由列表 spacing
            // 给出），行首形状图标按连通性着色（成功 tertiary / 失败 error）。
            FushiReorderableColumn(
              itemCount: _urls.length,
              keyForIndex: (int index) => ValueKey<String>(_urls[index].url),
              onReorder: _reorderUrls,
              spacing: fushiGroupedListGap(context),
              itemBuilder: (BuildContext context, int index) {
                final FushiClientUrl u = _urls[index];
                // 停用的行不显示上一轮测试结果：它不参与任何真实请求，留着 ✓
                // 会让人以为它在用（测试本身也只测启用行，见 _testAll）。
                final bool? ok = u.enabled ? _reachable[u.url] : null;
                // 标题优先显示对端设备名（同 host 的备用地址借组内的名字），URL
                // 退到副标题；没有名字的老条目 / 手输地址照旧以 URL 为标题。
                final String? peerName = interconnectPeerRowName(_book, u);
                // 53NT7G_tSO：窄屏（手机竖屏 ~360dp）上一排五个控件把标题挤到 0 宽，
                // 地址整行看不见、认不出是哪台。放不下时把次要动作挪到地址下方一行，
                // 只有开关留在行尾；宽屏照旧平铺在行尾。
                final List<Widget> actions = <Widget>[
                  // Gamepad/keyboard reorder equivalent for the drag handle.
                  FushiIconButton(
                    icon: FushiIcons.expandLess,
                    size: 18,
                    tooltip: t.move_up,
                    enabled: index > 0,
                    onTap: () => _reorderUrls(index, index - 1),
                  ),
                  FushiIconButton(
                    icon: FushiIcons.expandMore,
                    size: 18,
                    tooltip: t.move_down,
                    enabled: index < _urls.length - 1,
                    onTap: () => _reorderUrls(index, index + 1),
                  ),
                  // TODO-1330：失败后「重新配对」入口——复用 _attemptManualPair
                  // 的 v2 编排（探测 → 确认身份 → 按需输 PIN → 落 token+指纹），
                  // 不必删地址再手动重加。LAN 免 PIN 会话重配对无需任何输入；公网
                  // 会话仍需按对方 PIN（安全设计使然，host 屏此时会常驻显示 PIN）。
                  FushiIconButton(
                    icon: FushiIcons.sync,
                    size: 18,
                    tooltip: t.sync_pair_repair,
                    enabled: !_pairingManual,
                    onTap: () => _attemptManualPair(u),
                  ),
                  FushiIconButton(
                    icon: FushiIcons.delete,
                    size: 18,
                    tooltip: t.dialog_delete,
                    onTap: () => _deleteUrl(index),
                  ),
                ];
                final Widget toggle = adaptiveSwitch(
                  context: context,
                  value: u.enabled,
                  onChanged: (_) => _toggleUrl(index),
                );
                return FushiReorderDragListener(
                  key: ValueKey<String>(u.url),
                  index: index,
                  child: FushiGroupedListItem(
                    index: index,
                    count: _urls.length,
                    includeGap: false,
                    child: LayoutBuilder(
                      builder: (BuildContext context, BoxConstraints box) {
                        final bool compact =
                            box.maxWidth < _kInterconnectPeerRowWideMinWidth;
                        // BUG-4691：列表逐地址成行（排序 = 选路优先级，开关 / 测试 /
                        // 重新配对都按地址），同一台 host 的几条地址标题是同一个设备
                        // 名；注记标出第几条、什么网络、是否自动学到，免得看成重复配对。
                        final Widget? status = _urlRowSubtitle(
                          theme,
                          u.url,
                          ok,
                          address: peerName == null ? null : u.url,
                          note: interconnectPeerAddressNote(_book, u),
                        );
                        return FushiListItem(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          leading: FushiListLeadingIcon(
                            FushiIcons.server,
                            tone: ok == null
                                ? FushiCardTone.secondary
                                : (ok
                                      ? FushiCardTone.tertiary
                                      : FushiCardTone.error),
                          ),
                          // BUG-1184：标题是对端 URL，右侧还有一排控件；单行 ellipsis
                          // 在窄屏上只显示得到 `http…`，等于认不出是哪台设备。放宽两行。
                          titleMaxLines: 2,
                          title: Text(
                            peerName ?? u.url,
                            key: ValueKey<String>(
                              'interconnect-peer-title-${u.url}',
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: u.enabled
                                  ? theme.colorScheme.onSurface
                                  : theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          subtitle: compact
                              ? Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    ?status,
                                    Wrap(children: actions),
                                  ],
                                )
                              : status,
                          onTap: () => _addOrEditUrl(index: index),
                          trailing: compact
                              ? toggle
                              : Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    ...actions.take(2),
                                    toggle,
                                    ...actions.skip(2),
                                  ],
                                ),
                        );
                      },
                    ),
                  ),
                );
              },
            ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: <Widget>[
              FushiTextButton.icon(
                onPressed: _pairingManual ? null : () => _addOrEditUrl(),
                icon: _pairingManual
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: adaptiveIndicator(
                          context: context,
                          strokeWidth: 2,
                        ),
                      )
                    : const FushiIcon(FushiIcons.add, size: 18),
                label: Text(
                  _pairingManual ? t.sync_pair_pairing : t.dialog_add,
                ),
              ),
              // 扫码 / 粘贴链接：地址 + 证书指纹 + 一次性票据一次到手，不必同网段、
              // 不必手输（docs/specs/2026-09-28-interconnect-remote-reach.md §4）。
              if (interconnectPairQrScanSupported)
                FushiTextButton.icon(
                  onPressed: _pairingManual
                      ? null
                      : () => _pairFromLink(scan: true),
                  icon: const FushiIcon(FushiIcons.imageSearch, size: 18),
                  label: Text(t.sync_pair_scan),
                ),
              FushiTextButton.icon(
                onPressed: _pairingManual
                    ? null
                    : () => _pairFromLink(scan: false),
                icon: const FushiIcon(FushiIcons.link, size: 18),
                label: Text(t.sync_pair_link_paste),
              ),
              if (interconnectPairNfcWriteSupported &&
                  _book.hosts.any((HostIdentity h) => h is HostIdIdentity))
                FushiTextButton.icon(
                  onPressed: _writeNfcSticker,
                  icon: const FushiIcon(FushiIcons.touch, size: 18),
                  label: Text(t.sync_pair_nfc_write),
                ),
            ],
          ),
          // 设计稿 3：每台已配对 host 的「用这台服务器查词典」+ 可用词典 / 刷新。
          if (_urls.isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            Text(
              t.interconnect_lookup_section_title,
              style: settingsInlineSubheadStyle(context),
            ),
            const SizedBox(height: 8),
            InterconnectDictionaryLookupSection(
              book: _book,
              summaries: _dictionarySummaries,
              refreshingHosts: _refreshingDictionaryHosts,
              onLookupChanged: (String hostId, bool enabled) =>
                  unawaited(_setHostLookupEnabled(hostId, enabled)),
              onRefresh:
                  widget.settingsContext.appModel.remoteDictionaryCatalog ==
                      null
                  ? null
                  : (String hostId) =>
                        unawaited(_refreshHostDictionaries(hostId)),
            ),
          ],
          const SizedBox(height: 12),
          // TODO-1330 ④（改）：客户端令牌在配对成功后由 host 自动签发并填入，值是 host 按
          // 设备铸造的 per-peer token，与 host 面板显示的共享令牌天生不同。旧设计把这枚
          // 原始令牌当成一个显眼数字摆出来、再加说明解释「为何两端不一样」，反而让用户困惑。
          // 现在改为：已连接就只显示状态，原始令牌收进「手动填写」折叠项——手动粘贴对端令牌
          // 连接的回退路径仍在，只是不再和 host 端令牌摆成两个对不上的数字。per-peer 签发/
          // 鉴权/按设备吊销等后端安全机制一概不动。
          // 输入框里可能还留着手贴的凭据；没有任何对端时谈不上「已连接」。
          // 「已连接」状态（左）与「测试连接」（右）同一行。状态药丸自带 Align（loose 约束下
          // 撑满 Flexible 分到的宽度，药丸本体靠左），窄屏时它的文字在这份宽度里折行，
          // 按钮始终贴右；未连接时只剩 Spacer，按钮同样贴右。
          // 「已连接」是成功态：M3E tertiary 色块（Apple 落系统绿淡染）。
          // 「测试连接」探测配置的出站地址是否可达。两种角色可以并存：本机同时当主机也照样
          // 连出到这些 host，所以恒显示（以前按「本机是服务端」藏起来，是角色互斥时代的门）。
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Row(
                    children: <Widget>[
                      if (_tokenPresent && _urls.isNotEmpty)
                        Flexible(
                          child: _InterconnectStatusPill(
                            icon: FushiIcons.success,
                            label: t.sync_client_connected,
                            tone: FushiCardTone.tertiary,
                          ),
                        ),
                    ],
                  ),
                ),
                if (_isTesting)
                  SizedBox(
                    width: 24,
                    height: 24,
                    child: adaptiveIndicator(context: context, strokeWidth: 2),
                  )
                else
                  FushiFilledButton.tonal(
                    onPressed: _testAll,
                    child: Text(t.sync_test_connection),
                  ),
              ],
            ),
          ),
          FushiExpansionTile(
            tilePadding: EdgeInsets.zero,
            // 唯一的展开子项是带浮动标签的轮廓边框输入框：浮动后的标签骑在
            // 字段顶边、上半部分会溢出到字段上方（14sp 标签约 7px）。ExpansionTile 的
            // 展开体被 Expansible 包在 ClipRect 里（flutter widgets/expansible.dart），
            // childrenPadding 顶部为 0 时这半个标签被裁掉（BUG-755：「对端访问令牌」
            // 上半截不显示）。顶部留出浮动标签的溢出高度即可让标签完整渲染。
            childrenPadding: const EdgeInsets.only(top: 10),
            title: Text(
              t.sync_client_token_manual,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            children: <Widget>[
              FushiTextField(
                controller: _tokenController,
                focusNode: _tokenFocus,
                labelText: t.sync_client_token,
                onChanged: (_) => _saveToken(),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ── Shared v2 pairing orchestration ─────────────────────────────────

/// TODO-961: v2 配对编排共享层——手动 IP（[_FushiServerConfigWidget]）与 LAN 发现
/// （[_LanDiscoveryWidget]）共用同一套「确认身份 → 收 PIN → pair/v2 → 落
/// token+指纹」流程，杜绝两份编排漂移。宿主只需提供 [SettingsContext] 与忙态回调。
mixin _PairingV2FlowMixin<T extends StatefulWidget> on State<T> {
  /// 宿主 widget 的 SettingsContext（读 AppModel/database + 广播配置刷新）。
  SettingsContext get _pairSettingsContext;

  /// 配对进行中的忙态（宿主用它驱动 spinner / 禁点；可为 no-op，若宿主在外层
  /// 自己管理忙态）。
  void _setPairV2Busy(bool active);

  SyncRepository get _pairRepo =>
      SyncRepository(_pairSettingsContext.appModel.database);

  /// TODO-963 M2: 双确认 v2 配对的共享编排（手动 IP + LAN 发现复用）。
  /// 第一步弹窗确认 host 身份（展示名 + 指纹），第二步收 6 位 PIN（host pinRequired
  /// 时），随后跑 [FushiPairV2Client.pair]，成功后经 TOFU 记录器落 url+指纹+token。
  /// [fingerprint] 为 null 表示明文 http（无钉扎，pinned 探测退化为普通连接）。
  ///
  /// [baseUrl] 是落库 / 比指纹 / 判归属用的地址，[dialUrl] 是这次实际拨的（点对点地址
  /// 是本地转发口，只活在内存里）；缺省就是同一个。
  ///
  /// [hostId] 是 `/api/ping` 回报的 host 身份（老 host 为 null）：新 token 要同步到
  /// 这台 host 的全部地址（53NT7G_tSO，见 [SyncRepository.setFushiClientTokenForUrl]）。
  Future<void> _runPairingV2({
    required String baseUrl,
    required String? fingerprint,
    String? dialUrl,
    String? deviceName,
    String? hostId,
  }) async {
    // BUG-1557：**最先**拿已存指纹比。旧顺序是先用新指纹把整套跑完（确认身份 →
    // 输 PIN → pair/v2 把本机设备名/deviceId 送给对方 → host 都把 peer 行落了库），
    // 最后才在 [_onPairSuccess] → `addFushiClientUrl` 里发现指纹不符。那时中止已经晚了：
    // 一个冒充已知 host 的对端已经拿到了我的设备标识。铉扎的意义就是「握手前先判」。
    if (!await _ensurePinnedFingerprintTrusted(baseUrl, fingerprint)) return;

    // 地址归属闸：这条 URL 已归另一台已配对 host 时先问用户是否作为新设备配对，
    // 取消就中止（同样在握手之前，不把本机标识送给对端）。
    final _AddressOwnerDecision? owner = await _ensureAddressOwnerConfirmed(
      baseUrl,
      hostId,
    );
    if (!mounted || owner == null) return;

    // 第一重确认：核对要连接的设备身份（展示名 + 证书指纹）。
    final bool confirmed = await _confirmPairIdentity(
      deviceName: deviceName,
      fingerprint: fingerprint,
    );
    if (!mounted || !confirmed) return;

    // 第二重：收 PIN——但**只有 host 要求 PIN 时才弹输入框**。是否需要 PIN 由 host 的
    // pair/v2 响应（pinRequired）决定，client 不能在得到该响应前就盲目弹「输入对方
    // PIN」（TODO-1273：LAN 免 PIN 时 host 根本不显示 PIN，旧实现却总是弹，造成「让我
    // 输 PIN 但对方没 PIN、我没输 PIN 却还是配上了」的困惑）。故把 PIN 收集下沉为回调，
    // 交给 pair() 在确认 pinRequired 后按需触发。
    _setPairV2Busy(true);
    String? message;
    try {
      final FushiPairV2Client client = FushiPairV2Client(
        baseUrl: dialUrl ?? baseUrl,
        // 明文 http 无指纹钉扎：传空指纹时 pinned client 仍会构造但 http 不触发
        // 证书校验，故安全；真正的 https 必有指纹。
        expectedFingerprint: fingerprint ?? '',
      );
      // TODO-961 M1b: 上报本机稳定 deviceId，host 据此发 per-peer token 并落库。
      final String clientDeviceId = await _pairRepo.getOrCreateDeviceId();
      // 重配一条已带凭据的地址：向 host 取证「它是不是旧凭据的签发者」，有证据才把
      // 只有凭据作用域的老 host 的其余地址一起换新（design-b5-host-repair-evidence）。
      final String? previous = await interconnectPreviousCredential(
        _pairRepo,
        baseUrl,
        reassignOwner: owner.reassign,
      );
      final FushiPairV2Outcome outcome = await client.pair(
        deviceName: await _localDeviceName(),
        // 仅当 host 回报 pinRequired 时才被调用；LAN 免 PIN 全程不弹 PIN 框。
        pinProvider: _promptPairPinInput,
        clientDeviceId: clientDeviceId,
        // 证明 deviceId 真是本机：host 只给证明过设备钥匙的 peer「我的设备」资格。
        deviceKey: await _pairRepo.getOrCreateInterconnectDeviceKey(),
        previousCredential: previous,
      );
      if (!mounted) return;
      switch (outcome) {
        case FushiPairV2Success(
          :final String token,
          :final bool previousCredentialProven,
        ):
          message = await _onPairSuccess(
            baseUrl,
            token,
            fingerprint,
            hostId: hostId,
            owner: owner,
            deviceName: deviceName,
            evidence: interconnectIssueEvidence(
              previous,
              proven: previousCredentialProven,
            ),
          );
        case FushiPairV2Failure(:final String reason):
          // 'cancelled' = 用户在 PIN 输入框点了取消，静默收场不弹提示。
          message = reason == 'cancelled'
              ? null
              : _pairV2FailureMessage(reason);
      }
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('PairV2:$baseUrl', e, stack);
      message = t.sync_pair_failed;
    } finally {
      _setPairV2Busy(false);
    }
    if (mounted && message != null) _showSnackBar(context, message);
  }

  /// BUG-1557：握手前的 TOFU 闸。返回 true = 可以继续配对。
  ///
  /// - 本地没存过这条地址的指纹（首连）/ 本次是明文 http（无指纹）→ 放行，保持原行为。
  /// - 存过且相等 → 放行。
  /// - 存过但不等 → **当场中止**，并给用户一个显式的「清除已存指纹重新信任」出口：
  ///   host 真的重装 / 重置了证书时，没这个入口那条地址就永远修不好（只能删了重加）；
  ///   同意后只清指纹、**不**惄悉新指纹，下一步仍走完整双确认（展示新指纹供核对）。
  /// 地址归属闸（配对前）：[baseUrl] 那一行已归另一台 host（签发方 [hostId] 为空
  /// 或不同）时弹「作为新设备配对」确认框。返回 null = 用户取消，中止配对（不提示）；
  /// 否则 [_AddressOwnerDecision.reassign] 表示写 token 时是否改归属。
  Future<_AddressOwnerDecision?> _ensureAddressOwnerConfirmed(
    String baseUrl,
    String? hostId,
  ) async {
    final List<FushiClientUrl> rows = await _pairRepo.getFushiClientUrls();
    final FushiClientUrl? owner = interconnectAddressOwnerConflict(
      rows,
      baseUrl,
      incomingHostId: hostId,
    );
    if (owner == null) return const _AddressOwnerDecision.keep();
    final String ownerLabel = interconnectAddressOwnerLabel(
      await _pairRepo.getHostIdentityBook(),
      owner,
    );
    if (!mounted) return null;
    final bool ok = await confirmInterconnectAddressReassign(
      context,
      address: baseUrl,
      ownerLabel: ownerLabel,
    );
    if (!ok) return null;
    return _AddressOwnerDecision.reassignFrom(owner.hostId!);
  }

  /// 归属改动落库后修正指向这条地址的「下载执行设备」偏好。
  Future<void> _reconcileAfterAddressReassign(
    String baseUrl,
    _AddressOwnerDecision owner,
  ) async {
    final String? previous = owner.previousHostId;
    if (previous == null) return;
    await reconcileDownloadExecutionHostAfterReassign(
      _pairSettingsContext.appModel.prefsRepo,
      await _pairRepo.getHostIdentityBook(),
      url: baseUrl,
      previousHostId: previous,
    );
  }

  Future<bool> _ensurePinnedFingerprintTrusted(
    String baseUrl,
    String? fingerprint,
  ) async {
    if (fingerprint == null || fingerprint.isEmpty) return true;
    final String? stored = await _pairRepo.getFushiClientFingerprint(baseUrl);
    if (!mounted) return false;
    if (stored == null || stored.isEmpty) return true;
    if (fingerprintEquals(stored, fingerprint)) return true;
    final bool retrust = await _confirmFingerprintRetrust(
      stored: stored,
      incoming: fingerprint,
    );
    if (!mounted) return false;
    if (!retrust) {
      _showSnackBar(context, t.sync_pair_fingerprint_changed);
      return false;
    }
    await _pairRepo.clearFushiClientFingerprint(baseUrl);
    return mounted;
  }

  /// BUG-1557：指纹不符的告警弹窗 + 唯一的重新信任入口。两个指纹都展示出来供
  /// 用户与对方屏幕核对；默认动作是取消（安全侧）。
  Future<bool> _confirmFingerprintRetrust({
    required String stored,
    required String incoming,
  }) async {
    final bool? ok = await showAppDialog<bool>(
      context: context,
      builder: (BuildContext ctx) {
        final FushiDesignTokens tokens = FushiDesignTokens.of(ctx);
        return FushiDialogFrame(
          maxWidth: 460,
          insetPadding: EdgeInsets.symmetric(
            horizontal: tokens.spacing.card,
            vertical: tokens.spacing.card,
          ),
          scrollable: false,
          child: FushiModalSheetFrame(
            title: t.sync_pair_fingerprint_changed_title,
            leadingIcon: FushiIcons.warning,
            scrollable: true,
            bodyPadding: EdgeInsets.fromLTRB(
              tokens.spacing.card,
              0,
              tokens.spacing.card,
              tokens.spacing.gap,
            ),
            footerPadding: EdgeInsets.fromLTRB(
              tokens.spacing.card,
              tokens.spacing.gap,
              tokens.spacing.card,
              tokens.spacing.card,
            ),
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(t.sync_pair_fingerprint_changed_body),
                SizedBox(height: tokens.spacing.gap),
                Text(
                  t.sync_pair_fingerprint_stored_label,
                  style: Theme.of(ctx).textTheme.labelSmall,
                ),
                const SizedBox(height: 4),
                _InterconnectSecretCard(text: stored),
                SizedBox(height: tokens.spacing.gap),
                Text(
                  t.sync_pair_fingerprint_new_label,
                  style: Theme.of(ctx).textTheme.labelSmall,
                ),
                const SizedBox(height: 4),
                _InterconnectSecretCard(
                  text: incoming,
                  tone: FushiCardTone.error,
                ),
              ],
            ),
            footer: Wrap(
              alignment: WrapAlignment.end,
              spacing: tokens.spacing.gap,
              children: <Widget>[
                adaptiveDialogAction(
                  context: ctx,
                  isDefaultAction: true,
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(t.dialog_cancel),
                ),
                adaptiveDialogAction(
                  context: ctx,
                  isDestructiveAction: true,
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(t.sync_pair_fingerprint_retrust),
                ),
              ],
            ),
          ),
        );
      },
    );
    return ok ?? false;
  }

  /// 配对成功收尾：经 TOFU 记录器把 url+指纹+展示名写进候选列表（指纹变更会抛
  /// [FushiFingerprintMismatchException] → 告警，绝不覆盖），落 token，bump
  /// clientConfigRevision（client-config widget 监听后自动重载，单一真相源）。
  ///
  /// [deviceName] 是配对前 `/api/ping` 回报的 host 展示名（BUG-4322：以前这里写死 null，
  /// 手动地址配对的 host 只剩 URL）。
  Future<String> _onPairSuccess(
    String baseUrl,
    String token,
    String? fingerprint, {
    String? hostId,
    _AddressOwnerDecision owner = const _AddressOwnerDecision.keep(),
    String? deviceName,
    IssuedCredentialEvidence? evidence,
  }) async {
    // 与扫码 / 深链配对同一份落库（[recordInterconnectPairing]）：
    // BUG-1550：per-peer token 落在**这条地址**上（v185 起没有全局键）。共用一份
    // 全局键会让「配对第二台对端」把第一台的凭据覆盖掉，而第一台地址仍排在
    // 候选前列且可达 → 拿着别人的 token 撞 401 → 整个互联瘫痪。
    // 53NT7G_tSO：重新配对会作废本机在这台 host 上的旧 token，新 token 要落到这台
    // host 的全部地址（内网 / 外网 / IPv6 …），否则其余地址一律 401。
    try {
      await recordInterconnectPairing(
        _pairRepo,
        baseUrl: baseUrl,
        token: token,
        fingerprint: fingerprint,
        deviceName: deviceName,
        hostId: hostId,
        reassignOwner: owner.reassign,
        evidence: evidence,
      );
    } on FushiFingerprintMismatchException catch (e, stack) {
      ErrorLogService.instance.log('PairV2.fingerprintChanged', e, stack);
      return t.sync_pair_fingerprint_changed;
    } on InterconnectAddressOwnerConflict catch (e, stack) {
      // 只会在确认框与写入之间这条地址被并发改归了别的 host 时出现。
      ErrorLogService.instance.log('PairV2.addressOwnerConflict', e, stack);
      return t.sync_pair_address_owner_conflict;
    }
    await _reconcileAfterAddressReassign(baseUrl, owner);
    // 配对成功立即学一次 host 的地址集（IPv6 / 组网 / 公网 / P2P）：出了这个
    // 局域网也连得回来。失败只留痕，不影响配对结果。
    for (final FushiClientUrl u in await _pairRepo.getFushiClientUrls()) {
      if (u.url == baseUrl) {
        InterconnectAddressLearner(_pairRepo).refreshInBackground(u);
        break;
      }
    }
    // BUG-1693：配对**成功**才代表互联真的投入使用，此刻才落「互联已启用」。
    // 已启用时（本 UI 的常态——配置区本就门控于互联开关）是幂等 no-op。
    await _syncSettings(_pairSettingsContext).setInterconnectEnabled(true);
    _syncSettings(_pairSettingsContext).reloadClientConfig();
    return t.sync_pair_success;
  }

  /// BUG-1741：把**配对前探测**的失败分型翻成人话。
  ///
  /// 探测层此前把「证书对不上」「超时」「端口没人」「不是 Fushi」全压成一个
  /// null，UI 只能一律说「此地址未找到 Fushi 设备」——对着一台明明在线、只是证书
  /// 换了的机器说「这里没有设备」，用户的排查方向从第一步就是错的。
  ///
  /// [addressSaved] 由调用点显式声明「本条路径此刻是否已经把地址落进候选列表」：
  /// 手动输入 IP 的 [_addOrEditUrl] 在探测**之前**就 `_mutateUrls` 了，所以
  /// `sync_pair_not_fushi` 那句「已保存该地址」是实话；而发现列表的
  /// [_connectToDevice] 在同一分型上直接 return，一个字都没写进库。两条路径的
  /// 后半句正好相反，共用一句就必然有一边在说谎——所以这里**没有默认值**，
  /// 漏传是编译错误，而不是运行期的假承诺。
  String _pingFailureMessage(
    FushiPingFailure? failure, {
    required bool addressSaved,
  }) {
    switch (failure) {
      case FushiPingFailure.tls:
        return t.sync_pair_tls_failed;
      case FushiPingFailure.timeout:
        return t.sync_pair_timeout;
      case FushiPingFailure.unreachable:
        return t.sync_connection_failed;
      case FushiPingFailure.notFushi:
      case null:
        return addressSaved
            ? t.sync_pair_not_fushi
            : t.sync_pair_not_fushi_discovered;
    }
  }

  /// BUG-1741：TOFU 握手失败的人话。`notTls` 是最常见的一种——用户把明文 host
  /// 写成了 https，此时该说的是「改 scheme」而不是「配对失败」。
  String _tofuFailureMessage(FushiTofuFailure? failure) {
    switch (failure) {
      case FushiTofuFailure.notTls:
        return t.sync_pair_peer_not_https;
      case FushiTofuFailure.timeout:
        return t.sync_pair_timeout;
      case FushiTofuFailure.unreachable:
      case null:
        return t.sync_connection_failed;
    }
  }

  String _pairV2FailureMessage(String reason) =>
      interconnectPairFailureMessage(reason);

  Future<bool> _confirmPairIdentity({
    String? deviceName,
    String? fingerprint,
  }) => confirmInterconnectPairIdentity(
    context,
    deviceName: deviceName,
    fingerprint: fingerprint,
  );

  Future<String?> _promptPairPinInput() => promptInterconnectPairPin(context);

  /// This device's own advertised name, sent to the host so its approval prompt
  /// (and later its paired-devices list) can identify who is asking. Sourced
  /// from the platform device-info service so mobile clients report their real
  /// hardware model instead of Android's meaningless "localhost" hostname
  /// (TODO-1356), never advertising "localhost" as the device name.
  Future<String> _localDeviceName() => resolveInterconnectDeviceName(
    _pairSettingsContext.appModel.platformServices.deviceInfo,
  );
}

// ── Server mode widget ──────────────────────────────────────────────

class _ServerModeWidget extends StatefulWidget {
  const _ServerModeWidget({required this.settingsContext});
  final SettingsContext settingsContext;

  @override
  State<_ServerModeWidget> createState() => _ServerModeWidgetState();
}

class _ServerModeWidgetState extends State<_ServerModeWidget>
    with StateResourceScope<_ServerModeWidget> {
  bool _enabled = false;
  int _port = SyncRepository.defaultServerPort;
  // TODO-961: 互联加密（HTTPS/TLS + TOFU 指纹钉扎）开关状态，镜像
  // sync_server_tls_enabled 偏好。
  bool _tlsEnabled = false;
  String? _token;
  late final TextEditingController _portController;

  /// 公网 / 反代 / DDNS 地址（每行一个），经 /api/host/addresses 公布给已配对设备。
  late final TextEditingController _publicUrlsController;

  /// P2P 隧道（docs/specs/2026-09-28-interconnect-remote-reach.md §5 / §6）。
  bool _p2pEnabled = false;
  late final TextEditingController _p2pRelayController;
  bool _loaded = false;

  // TODO-961 M1b: 已配对设备（per-peer token 表 fushi_paired_peers 的行）。开启
  // 主机时加载，用于「移除已配对设备」列表；吊销后刷新。
  List<FushiPairedPeerRow> _pairedPeers = const <FushiPairedPeerRow>[];

  /// 被标记为「我的设备」的已配对 peer（可跟随本机账户自动登录）。
  Set<String> _ownerPeerIds = const <String>{};

  /// 可以远程永久删除本机复习笔记的 peer。
  Set<String> _srsPurgePeerIds = const <String>{};

  /// 配对时证明过设备钥匙的已配对 peer：只有它们能被标成「我的设备」。
  Set<String> _keyVerifiedPeerIds = const <String>{};

  /// Windows 防火墙入站检测结论（反馈 AykJlGhUea）：仅 Windows 且主机运行时检测，
  /// 每条规则只作排查线索，不能据此推断当前端口一定被拦截。
  WindowsFirewallCheckResult _firewallCheck =
      const WindowsFirewallCheckResult.unsupported();

  /// 最近一次撞端口冲突号：不为空时即使开关已拨回关闭，仍保留端口输入框与冲突卡片，
  /// 避免「打不开开关 → 看不到端口框 → 换不了端口」的死循环。
  int? _portConflict;
  bool _pickingFreePort = false;

  // The FushiSyncServer + LAN broadcast are owned app-wide by
  // appModel.syncServerController now, NOT by this page (BUG-085). This widget
  // is a thin view that drives start/stop and reflects its running state.
  FushiSyncServerController get _serverController =>
      widget.settingsContext.appModel.syncHost.syncServerController;

  @override
  void initState() {
    super.initState();
    _portController = TextEditingController(text: '$_port');
    _publicUrlsController = TextEditingController();
    _p2pRelayController = TextEditingController();
    // app 级的服务器控制器（BUG-085：由 AppModel 持有，不随本页销毁）。
    listenTo(_serverController, _onServerChanged);
    // Rebuild when the client-connection flag flips so the toggle re-gates.
    listenTo(
      _syncSettings(widget.settingsContext).roleRevision,
      _onRoleRevision,
    );
    _loadSettings();
  }

  @override
  void dispose() {
    _portController.dispose();
    _publicUrlsController.dispose();
    _p2pRelayController.dispose();
    // NOTE: do NOT stop the server here. It is owned app-wide by AppModel now
    // (BUG-085); leaving this settings page must not kill the running host.
    super.dispose();
  }

  /// P2P 开关 / 中继保存之后：隧道没挂上就把原因报出来（与启动失败同一条提示通道）。
  void _reportP2pFailure() {
    final String? error = _serverController.p2pLastError;
    if (error != null && mounted) {
      _showSnackBar(context, t.sync_error(message: error));
    }
  }

  void _onRoleRevision() {
    if (mounted) setState(() {});
  }

  void _onServerChanged() {
    if (!mounted) return;
    setState(() {});
    // BUG-1558：controller 在已配对设备表变动时也会通知（新设备配对成功 /
    // 吊销）。只 setState 重建不够——列表数据在 [_pairedPeers] 里，不重拉就永远
    // 是进页那一刻的快照，用户在设置页看着对方配对成功却不见新设备。
    unawaited(_reloadPairedPeers());
  }

  Future<void> _loadSettings() async {
    final repo = SyncRepository(widget.settingsContext.appModel.database);
    final enabled = await repo.isServerEnabled();
    final port = await repo.getServerPort();
    final bool tlsEnabled = await repo.getServerTlsEnabled();
    var token = await repo.getServerPassword();
    if (token == null) {
      token = FushiSyncServer.generateToken();
      await repo.setServerPassword(token);
    }
    // TODO-961 M1b: 预取已配对设备（server 开启时才展示列表，但不阻塞开关加载）。
    final List<FushiPairedPeerRow> peers = await _serverController
        .pairedPeers();
    final Set<String> owners = await _serverController.ownerDevicePeerIds();
    final Set<String> purgers = await _serverController.srsPurgePeerIds();
    final Set<String> keyVerified = await _serverController
        .deviceKeyVerifiedPeerIds();
    final List<String> publicUrls = await repo.getInterconnectPublicUrls();
    final bool p2pEnabled = await repo.isInterconnectP2pEnabled();
    final List<String> relayUrls = await repo.getInterconnectP2pRelayUrls();
    if (mounted) {
      _publicUrlsController.text = publicUrls.join('\n');
      _p2pRelayController.text = relayUrls.join('\n');
      setState(() {
        _p2pEnabled = p2pEnabled;
        _enabled = enabled;
        _tlsEnabled = tlsEnabled;
        _port = port;
        _portController.text = '$port';
        _token = token;
        _pairedPeers = peers;
        _ownerPeerIds = owners;
        _srsPurgePeerIds = purgers;
        _keyVerifiedPeerIds = keyVerified;
        _loaded = true;
        _portConflict = _serverController.lastPortConflict;
      });
      _syncSettings(widget.settingsContext).setServerEnabled(enabled);
      // The app-level controller already starts the host on launch; this is an
      // idempotent belt-and-suspenders for the rare case the page opens before
      // that ran. start() no-ops when already running.
      // BUG-1563：这次启动同样可能失败（端口被别的进程占了）。丢掉 outcome 就会让
      // 开关停在「已启用」而 host 根本没起来。
      if (enabled) {
        _applyStartOutcome(await _serverController.startIfEnabled());
      }
    }
  }

  /// 公网地址每次 capabilities / 地址集请求实时读，改完不必重启互联服务。
  Future<void> _setPublicUrls(String raw) async {
    await SyncRepository(
      widget.settingsContext.appModel.database,
    ).setInterconnectPublicUrls(raw.split(RegExp(r'[\r\n]+')));
  }

  /// Persist an edited port (no live restart — the new port applies next time
  /// the server starts, so a half-typed value never bounces the running one).
  Future<void> _setPort(String raw) async {
    final int? parsed = int.tryParse(raw.trim());
    if (parsed == null || parsed < 1 || parsed > 65535 || parsed == _port) {
      return;
    }
    setState(() => _port = parsed);
    await setInterconnectHostPort(
      SyncRepository(widget.settingsContext.appModel.database),
      raw,
    );
    // 主页「主机服务」入口行的端口摘要跟着走（C2）。
    _syncSettings(widget.settingsContext).serverPort = parsed;
  }

  /// On commit, snap the field back to the persisted port when the typed value
  /// is non-numeric or out of range, so the field text can't drift away from
  /// the effective port (e.g. typing 70000 leaves the stored 7000 visible).
  void _reconcilePortField(String raw) {
    final int? parsed = int.tryParse(raw.trim());
    if (parsed == null || parsed < 1 || parsed > 65535) {
      if (_portController.text != '$_port') _portController.text = '$_port';
    }
  }

  /// 消费一次 host 启动/重启的结果（BUG-1563）。
  ///
  /// 成功 → 同步角色锁；失败 → 把开关拨回**真实**状态（host 并没有在跑）并把原因
  /// 上屏。此前只有开关那条路径认真读了 outcome，换 token / 开 TLS / 开页兜底启动
  /// 三处都把返回值直接丢掉：端口被占或证书生成失败时 host 静默消失，UI 却一直显示
  /// 「正在运行」，对端连不上而用户完全不知道发生过什么。
  ///
  /// 注意只动内存态：`serverEnabled` 这个持久意图由 controller 自己管（瞬时端口冲突
  /// 不该抹掉用户的选择，见 [FushiSyncServerController.start] 的 BUG-160 说明）。
  void _applyStartOutcome(FushiServerStartOutcome outcome) {
    if (!mounted) return;
    switch (outcome) {
      case FushiServerStarted():
        setState(() {
          _enabled = true;
          _portConflict = null;
        });
        _syncSettings(widget.settingsContext).setServerEnabled(true);
        unawaited(_checkWindowsFirewall());
      case FushiServerPortInUse(:final int port):
        setState(() {
          _enabled = false;
          _portConflict = port;
        });
        _syncSettings(widget.settingsContext).setServerEnabled(false);
        _showSnackBar(context, t.sync_server_port_in_use(port: port));
      case FushiServerStartError(:final String message):
        setState(() => _enabled = false);
        _syncSettings(widget.settingsContext).setServerEnabled(false);
        _showSnackBar(context, t.sync_error(message: message));
    }
  }

  Future<void> _regenerateToken() async {
    final SyncRepository repo = SyncRepository(
      widget.settingsContext.appModel.database,
    );
    // 与 CLI（config run sync.server_mode --arg op=reset_token）同一个函数：写新令牌，
    // host 在跑时重启让它生效。BUG-1563：重启结果必须消费——start 失败就等于用户
    // 点了「重新生成令牌」把自己的 host 关掉了。
    final FushiServerStartOutcome? outcome =
        await regenerateInterconnectHostToken(repo, _serverController);
    final String? token = await repo.getServerPassword();
    if (!mounted) return;
    setState(() => _token = token);
    if (outcome != null) _applyStartOutcome(outcome);
  }

  /// TODO-961: 切换互联加密（HTTPS/TLS）。持久化后若 host 正在运行则重启使新
  /// scheme 立即生效（含 mDNS TXT tls 标志随广播更新）；scheme 变了已配对设备的
  /// 存量 URL/指纹不再匹配，提示需重新配对。
  Future<void> _setTlsEnabled(bool v) async {
    setState(() => _tlsEnabled = v);
    // 与 CLI（config run sync.server_mode --arg op=set --arg tls=…）同一个函数。
    final FushiServerStartOutcome? outcome = await setInterconnectHostTls(
      SyncRepository(widget.settingsContext.appModel.database),
      _serverController,
      v,
    );
    if (!mounted) return;
    // BUG-1563：开 TLS 要生成/加载自签证书再重新绑端口，是最容易失败的一次重启；
    // 失败改走 [_applyStartOutcome]：说清原因 + 开关回落真实状态，不再弹重新配对提示。
    // 要不要提示由 CLI 共用的 [interconnectTlsRepairHintApplies] 判。
    if (outcome != null && !interconnectTlsRepairHintApplies(outcome)) {
      _applyStartOutcome(outcome);
      return;
    }
    if (mounted) _showSnackBar(context, t.sync_server_tls_repair_hint);
  }

  /// TODO-961 M1b: 重新拉取已配对设备列表（吊销 / 页面重进后刷新）。
  Future<void> _reloadPairedPeers() async {
    final List<FushiPairedPeerRow> peers = await _serverController
        .pairedPeers();
    final Set<String> owners = await _serverController.ownerDevicePeerIds();
    final Set<String> purgers = await _serverController.srsPurgePeerIds();
    final Set<String> keyVerified = await _serverController
        .deviceKeyVerifiedPeerIds();
    if (mounted) {
      setState(() {
        _pairedPeers = peers;
        _ownerPeerIds = owners;
        _srsPurgePeerIds = purgers;
        _keyVerifiedPeerIds = keyVerified;
      });
    }
  }

  /// 标记 / 取消「我的设备」：只有被标记的已配对设备能跟随本机 Fushi 账户自动登录。
  Future<void> _toggleOwnerDevice(FushiPairedPeerRow peer) async {
    await _serverController.setOwnerDevicePeer(
      peer.peerId,
      !_ownerPeerIds.contains(peer.peerId),
    );
    await _reloadPairedPeers();
  }

  /// 允许 / 收回一台「我的设备」远程永久删除本机的复习笔记。允许之前说清楚后果。
  Future<void> _toggleSrsPurge(FushiPairedPeerRow peer) async {
    final bool allow = !_srsPurgePeerIds.contains(peer.peerId);
    if (allow) {
      final bool ok = await showFushiConfirmDialog(
        context: context,
        title: t.sync_paired_peer_purge_allow,
        message: t.sync_paired_peer_purge_confirm(name: _pairedPeerName(peer)),
        confirmLabel: t.sync_paired_peer_purge_confirm_action,
        icon: FushiIcons.deleteSweep,
        destructive: true,
      );
      if (!ok || !mounted) return;
    }
    await _serverController.setSrsPurgePeer(peer.peerId, allow);
    await _reloadPairedPeers();
  }

  String _pairedPeerName(FushiPairedPeerRow peer) {
    final String name = peer.deviceName?.trim() ?? '';
    return name.isEmpty ? t.sync_paired_peer_unknown : name;
  }

  /// 一键探测相邻空闲端口，持久化后立即启动主机。
  Future<void> _pickFreePortAndStart() async {
    if (_pickingFreePort) return;
    setState(() => _pickingFreePort = true);
    try {
      final int? freePort = await findAvailableInterconnectPort(
        preferredStart: _port + 1,
      );
      if (!mounted) return;
      if (freePort == null) {
        _showSnackBar(
          context,
          t.sync_server_port_in_use(port: _portConflict ?? _port),
        );
        return;
      }
      setState(() {
        _port = freePort;
        _portController.text = '$freePort';
      });
      await setInterconnectHostPort(
        SyncRepository(widget.settingsContext.appModel.database),
        '$freePort',
      );
      if (!mounted) return;
      _syncSettings(widget.settingsContext).serverPort = freePort;
      setState(() => _enabled = true);
      _applyStartOutcome(await _serverController.start());
    } finally {
      if (mounted) setState(() => _pickingFreePort = false);
    }
  }

  /// 只读检查本机 Windows 防火墙是否存在阻断当前 `fushi.exe` 的显式入站 Block 规则。
  Future<void> _checkWindowsFirewall() async {
    if (!WindowsInterconnectFirewall.instance.isSupported) return;
    final WindowsFirewallCheckResult result = await WindowsInterconnectFirewall
        .instance
        .checkInboundBlocked();
    if (mounted) {
      setState(() => _firewallCheck = result);
    }
  }

  /// TODO-961 M1b: 移除一台已配对设备——删其 per-peer token 行，该设备下次请求即被
  /// 401 拒绝（吊销即时生效，controller 内部会清 server token 缓存）。
  Future<void> _revokePeer(FushiPairedPeerRow peer) async {
    final bool removed = await _serverController.revokePeer(peer.peerId);
    await _reloadPairedPeers();
    if (mounted && removed) {
      _showSnackBar(context, t.sync_paired_peer_removed);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) return const SizedBox.shrink();
    final bool running = _serverController.isRunning;
    // 两种角色可以并存（拍板台 review-interconnect-role-single-source 选 B）：本机连着别的
    // host 时照样能当主机，开关不上锁。
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: SettingsCardBody(
        children: <Widget>[
          SettingsGroupRows.fields(
            fields: <Widget>[
              AdaptiveSettingsSwitchRow(
                title: t.sync_server_enable,
                subtitle: running
                    ? t.sync_server_running
                    : t.sync_server_stopped,
                value: _enabled,
                onChanged: (bool v) async {
                  if (v) {
                    // TODO-961 B 段：全新设备首次启用 hosting 默认勾上 TLS（仅当
                    // TLS 与 serverEnabled 两个偏好 key 都从未写入过；存量用户
                    // 保持现状不动，见 applyFirstHostingTlsDefault 文档）。
                    final bool tlsDefaulted = await SyncRepository(
                      widget.settingsContext.appModel.database,
                    ).applyFirstHostingTlsDefault();
                    if (!mounted) return;
                    if (tlsDefaulted) setState(() => _tlsEnabled = true);
                    // Reflect the toggle while starting; the controller
                    // persists enabled on success and resets it on failure
                    // (HBK-AUDIT-167).
                    setState(() => _enabled = true);
                    // BUG-1563：四个启动路径（开关 / 换 token / 开 TLS / 开页
                    // 兜底）共用同一个 outcome 消费点，不再各写各的 switch。
                    _applyStartOutcome(await _serverController.start());
                  } else {
                    setState(() {
                      _enabled = false;
                      _portConflict = null;
                    });
                    _syncSettings(
                      widget.settingsContext,
                    ).setServerEnabled(false);
                    await _serverController.stop(persistDisabled: true);
                  }
                },
              ),
              if (_enabled || _portConflict != null)
                FushiTextField(
                  controller: _portController,
                  labelText: t.sync_server_port,
                  keyboardType: TextInputType.number,
                  onChanged: _setPort,
                  onSubmitted: _reconcilePortField,
                ),
            ],
          ),
          if (!running && _portConflict != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: _InterconnectPortConflictBanner(
                port: _portConflict!,
                busy: _pickingFreePort,
                onPickFreePort: _pickFreePortAndStart,
              ),
            ),
          if (_enabled) ...<Widget>[
            if (running)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: _InterconnectStatusPill(
                  icon: FushiIcons.success,
                  label:
                      '${t.sync_server_running}: ${_serverController.boundPort}',
                  tone: FushiCardTone.tertiary,
                ),
              ),
            if (running && _firewallCheck.isBlocked)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: _WindowsFirewallBlockedBanner(_firewallCheck),
              ),
            // 扫码配对：一次性票据 + 地址集 + 证书指纹，另一台设备不必同网段、
            // 不必手输（docs/specs/2026-09-28-interconnect-remote-reach.md §4）。
            if (running)
              Align(
                alignment: Alignment.centerLeft,
                child: FushiTextButton.icon(
                  onPressed: () =>
                      showInterconnectPairQrDialog(context, _serverController),
                  icon: const FushiIcon(FushiIcons.share, size: 18),
                  label: Text(t.sync_pair_qr_show),
                ),
              ),
            const SizedBox(height: 8),
            SettingsGroupRows.fields(
              fields: <Widget>[
                // TODO-961: 互联加密开关——接 setServerTlsEnabled（自签证书 + TOFU
                // 指纹钉扎的用户入口）。
                AdaptiveSettingsSwitchRow(
                  title: t.sync_server_tls_enable,
                  subtitle: t.sync_server_tls_repair_hint,
                  value: _tlsEnabled,
                  onChanged: (bool v) => _setTlsEnabled(v),
                ),
                FushiTextField(
                  controller: _publicUrlsController,
                  labelText: t.sync_server_public_urls,
                  hintText: t.sync_server_public_urls_hint,
                  keyboardType: TextInputType.multiline,
                  maxLines: 3,
                  minLines: 1,
                  onChanged: _setPublicUrls,
                ),
                // P2P 隧道（fushi_p2p 是硬依赖，每个平台都随包）。
                AdaptiveSettingsSwitchRow(
                  title: t.sync_p2p_enable,
                  // 隧道没挂上（含原生库加载不了）时这一行直接显示原因：开关表示的是用户的
                  // 选择，不能让它在失败时看起来和成功一样。
                  subtitle: switch (_serverController.p2pLastError) {
                    final String error when _p2pEnabled => t.sync_error(
                      message: error,
                    ),
                    _ => t.sync_p2p_enable_hint,
                  },
                  value: _p2pEnabled,
                  onChanged: (bool v) async {
                    setState(() => _p2pEnabled = v);
                    await _serverController.setP2pEnabled(v);
                    _reportP2pFailure();
                  },
                ),
                if (_p2pEnabled)
                  FushiTextField(
                    controller: _p2pRelayController,
                    labelText: t.sync_p2p_relay_urls,
                    hintText: t.sync_p2p_relay_urls_hint,
                    keyboardType: TextInputType.multiline,
                    maxLines: 3,
                    minLines: 1,
                  ),
              ],
            ),
            if (_p2pEnabled)
              // 显式保存才重建端点：多行框里回车只是换行，逐字重建又会在半截
              // 地址上反复断连。
              Align(
                alignment: Alignment.centerRight,
                child: FushiTextButton(
                  onPressed: () async {
                    await _serverController.setP2pRelayUrls(
                      _p2pRelayController.text.split(RegExp(r'[\r\n]+')),
                    );
                    _reportP2pFailure();
                  },
                  child: Text(t.dialog_save),
                ),
              ),
            const SizedBox(height: 12),
            Text(t.sync_server_token, style: settingsFieldLabelStyle(context)),
            const SizedBox(height: 4),
            // BUG-1184：令牌是等宽长串，原先硬钳 2 行且无 ellipsis —— 窄屏上尾部被
            // 直接切掉且毫无提示。令牌必须整串可见（用户要照着输/核对），去掉行数上限。
            // M3E 大号等宽数字卡（primary 色块）：令牌整串可见、可选中。
            _InterconnectSecretCard(
              text: _token ?? '',
              tone: FushiCardTone.primary,
              large: true,
            ),
            const SizedBox(height: 8),
            // BUG-1184：两个 icon+label 按钮此前用 Row，窄屏（尤其英文/德文文案更长）
            // 合计宽度超过设置面板宽 → 真 RenderFlex overflow。改 Wrap 自然换行。
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 4,
              children: <Widget>[
                FushiTextButton.icon(
                  onPressed: () {
                    if (_token != null) {
                      FlutterClipboard.copy(_token!);
                      _showSnackBar(context, t.sync_server_copy_token);
                    }
                  },
                  icon: const FushiIcon(FushiIcons.copy, size: 18),
                  label: Text(t.sync_server_copy_token),
                ),
                FushiTextButton.icon(
                  onPressed: _regenerateToken,
                  icon: const FushiIcon(FushiIcons.refresh, size: 18),
                  label: Text(t.sync_server_regenerate_token),
                ),
              ],
            ),
            // TODO-961 M1b: 已配对设备列表 + 逐台移除（吊销 per-peer token）。
            const SizedBox(height: 16),
            Text(
              t.sync_paired_peers_title,
              style: settingsFieldLabelStyle(context),
            ),
            const SizedBox(height: 4),
            if (_pairedPeers.isEmpty)
              _InterconnectInlineNotice(
                icon: FushiIcons.devices,
                message: t.sync_paired_peers_empty,
              )
            else
              // M3E 分段卡片列表：每台已配对设备一格，错峰进场。
              FushiGroupedList(
                children: <Widget>[
                  for (int i = 0; i < _pairedPeers.length; i++)
                    _pairedPeerRow(context, i, _pairedPeers[i]),
                ],
              ),
          ],
        ],
      ),
    );
  }

  Widget _pairedPeerRow(
    BuildContext context,
    int index,
    FushiPairedPeerRow peer,
  ) {
    final bool owner = _ownerPeerIds.contains(peer.peerId);
    // 没证明过设备钥匙的 peer（旧版 client 配的）不能标成「我的设备」：不给按钮，
    // 而不是给一个点了没反应的按钮。对方升级后重新配对一次即可。
    final bool canMarkOwner =
        owner || _keyVerifiedPeerIds.contains(peer.peerId);
    final String? ip =
        (peer.lastSeenIp != null && peer.lastSeenIp!.trim().isNotEmpty)
        ? peer.lastSeenIp
        : null;
    final bool mayPurge = _srsPurgePeerIds.contains(peer.peerId);
    final String subtitle = <String>[
      if (owner) t.sync_paired_peer_owner_badge,
      if (mayPurge) t.sync_paired_peer_purge_badge,
      ?ip,
    ].join(' · ');
    return FushiStaggeredEntrance(
      key: ValueKey<Object>(peer.peerId),
      index: index,
      child: FushiListItem(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        leading: const FushiListLeadingIcon(FushiIcons.devices),
        // BUG-1184：设备名由用户自定义，可以很长；行高自由，放宽两行。
        titleMaxLines: 2,
        title: Text(
          _pairedPeerName(peer),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: subtitle.isEmpty
            ? null
            : Text(subtitle, style: Theme.of(context).textTheme.bodySmall),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (owner)
              FushiIconButton(
                key: ValueKey<String>('paired-peer-srs-purge-${peer.peerId}'),
                icon: FushiIcons.deleteSweep,
                size: 18,
                tooltip: mayPurge
                    ? t.sync_paired_peer_purge_deny
                    : t.sync_paired_peer_purge_allow,
                enabledColor: mayPurge
                    ? Theme.of(context).colorScheme.error
                    : null,
                onTap: () => _toggleSrsPurge(peer),
              ),
            if (canMarkOwner)
              FushiIconButton(
                icon: owner ? FushiIcons.personCheck : FushiIcons.person,
                size: 18,
                tooltip: owner
                    ? t.sync_paired_peer_owner_unmark
                    : t.sync_paired_peer_owner_mark,
                enabledColor: owner
                    ? Theme.of(context).colorScheme.primary
                    : null,
                onTap: () => _toggleOwnerDevice(peer),
              ),
            FushiIconButton(
              icon: FushiIcons.delete,
              size: 18,
              tooltip: t.sync_paired_peer_remove,
              onTap: () => _revokePeer(peer),
            ),
          ],
        ),
      ),
    );
  }
}

// ── LAN discovery widget ────────────────────────────────────────────

class _LanDiscoveryWidget extends StatefulWidget {
  const _LanDiscoveryWidget({required this.settingsContext});
  final SettingsContext settingsContext;

  @override
  State<_LanDiscoveryWidget> createState() => _LanDiscoveryWidgetState();
}

class _LanDiscoveryWidgetState extends State<_LanDiscoveryWidget>
    with
        _PairingV2FlowMixin<_LanDiscoveryWidget>,
        StateResourceScope<_LanDiscoveryWidget> {
  @override
  SettingsContext get _pairSettingsContext => widget.settingsContext;

  /// 忙态由 [_pairingUrl] 在 [_connectToDevice] 全程驱动（进入即设、finally 清、
  /// 覆盖整个 v2 编排 await），无需在编排回调里二次翻转。
  @override
  void _setPairV2Busy(bool active) {}

  LanDiscoveryService? _discovery;
  List<FushiDevice> _devices = <FushiDevice>[];
  bool _scanning = false;
  bool _scanFailed = false;
  StreamSubscription<List<FushiDevice>>? _devicesSub;
  // webDavUrl of the device currently awaiting the host's pairing approval, or
  // null when idle. Drives the per-row spinner and blocks concurrent attempts.
  String? _pairingUrl;

  @override
  void initState() {
    super.initState();
    // Rebuild when the server-enabled flag flips so device taps re-gate.
    listenTo(
      _syncSettings(widget.settingsContext).roleRevision,
      _onRoleRevision,
    );
    _init();
  }

  void _onRoleRevision() {
    if (mounted) setState(() {});
  }

  Future<void> _init() async {
    try {
      final String deviceId = await SyncRepository(
        widget.settingsContext.appModel.database,
      ).getOrCreateDeviceId();
      if (!mounted) return;
      final LanDiscoveryService discovery = LanDiscoveryService(
        deviceId: deviceId,
      );
      _discovery = discovery;
      // Register with the app-level controller so the app-exit hook can stop
      // this Bonsoir browser before the engine is torn down (TODO-036). The
      // widget still owns dispose()/unregister for the normal page-close path.
      widget.settingsContext.appModel.syncHost.syncServerController
          .registerDiscovery(discovery);
      await _startScan();
    } catch (e, stack) {
      // Loading the device id (a DB read) can throw; surface it as a scan
      // failure instead of silently never starting discovery (don't swallow).
      ErrorLogService.instance.log('LanDiscovery.init', e, stack);
      if (mounted) setState(() => _scanFailed = true);
    }
  }

  @override
  void dispose() {
    _devicesSub?.cancel();
    final LanDiscoveryService? discovery = _discovery;
    if (discovery != null) {
      // Drop it from the exit-teardown set first (idempotent) so the controller
      // never double-disposes an already-disposed browser.
      widget.settingsContext.appModel.syncHost.syncServerController
          .unregisterDiscovery(discovery);
      discovery.dispose();
    }
    super.dispose();
  }

  Future<void> _startScan() async {
    final LanDiscoveryService? discovery = _discovery;
    if (discovery == null) return;
    setState(() {
      _scanning = true;
      _scanFailed = false;
    });
    // BUG-1554：重扫前先退订上一条，否则每次重扫都留下一条仍在派发的订阅
    // （设备列表被多份同源事件反复刷、页面关闭时只取消得掉最后一条）。
    await _devicesSub?.cancel();
    _devicesSub = ownSubscription(
      discovery.devices.listen((List<FushiDevice> devices) {
        if (mounted) setState(() => _devices = devices);
      }),
      slot: #devices,
    );
    try {
      await discovery.startDiscovery();
    } catch (e, stack) {
      // Surface the failure instead of showing an empty "no devices" list with
      // no hint that the scan itself failed (permissions/firewall) — HBK-AUDIT-164.
      ErrorLogService.instance.log('LanDiscovery.scan', e, stack);
      if (mounted) setState(() => _scanFailed = true);
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  /// TODO-961: 发现列表点击配对走 v2——先探测 scheme（TXT tls 标志定顺序、
  /// /api/ping 定案；https 先 TOFU 捕获指纹再钉扎读），再复用与手动 IP 同一条
  /// [_runPairingV2] 编排（TOFU→PIN→token+指纹落库）。老 host（无 /api/ping 或
  /// 不支持 v2）回落 [_pairLegacyV1] 明文老路径，行为零变化。
  Future<void> _connectToDevice(FushiDevice device) async {
    // One pairing attempt at a time: the awaited flow can hang for up to a
    // minute waiting on the host's approval dialog.
    if (_pairingUrl != null) return;
    final state = _syncSettings(widget.settingsContext);
    final repo = SyncRepository(widget.settingsContext.appModel.database);
    // BUG-1693：这里**不再**预写「互联已启用」。旧实现在探测/配对之前就
    // setInterconnectEnabled(true) 且失败不回滚——点一下就把开关写死。启用挪到
    // 配对真正成功的收尾（v2 走 [_onPairSuccess]，v1 走 [_pairLegacyV1] 拿到
    // token 之后），失败路径不留任何持久化副作用。

    setState(() => _pairingUrl = device.webDavUrl);
    try {
      final DiscoveredPairingProbeOutcome outcome =
          await probeDiscoveredPairingEndpointDetailed(
            host: device.host,
            port: device.port,
            tlsAdvertised: device.tlsEnabled,
          );
      if (!mounted) return;
      final DiscoveredPairingProbeResult? probe = outcome.result;
      if (probe != null && probe.ping.supportsPairV2) {
        // 先记录探明 scheme 的地址（host 拒绝也保留，可回退手粘 token）；钉扎
        // 指纹在配对成功后经 _onPairSuccess 落库（TOFU 记录器）。
        await repo.addFushiClientUrl(probe.baseUrl);
        // A client connection now exists → lock this device out of server mode.
        state.setHasClientConnection(true);
        await _runPairingV2(
          baseUrl: probe.baseUrl,
          fingerprint: probe.fingerprint,
          deviceName: (probe.ping.deviceName?.trim().isNotEmpty ?? false)
              ? probe.ping.deviceName
              : device.name,
          hostId: probe.ping.hostId,
        );
        return;
      }
      // BUG-1741：对端确证讲 TLS（或 mDNS 明说 tls=1）时**禁止**回落 v1。
      //
      // v1 只会往 `device.webDavUrl` 发明文 POST。那个 getter 自 BUG-1693
      // （`7e34a350a1`）起已按 `tlsEnabled` 出 scheme，**不再**硬编码 http；真正
      // 的残留缺口是它的唯一依据来自 mDNS TXT，而 resolve 丢 TXT 在部分平台真实
      // 存在 → `tlsEnabled=false` → webDavUrl 退回 `http://`。TLS host 只
      // `bindSecure` 一个 socket、根本不 bind 明文端口，这一发必然抛，最后换来
      // 一句「配对失败」——真实原因（证书不符 / 超时）在三层探测里已经被吞光。
      // 更糟的是它还会把那条错的 http:// 地址写进候选列表，从此那台设备每次
      // 「测试连接」都失败，且 UI 里看不出 scheme 错了。改用探测实测到的
      // `probe?.baseUrl` 才是不依赖 TXT 的真相源。
      if (probe == null && (outcome.peerSpeaksTls || device.tlsEnabled)) {
        // 这条分支直接 return，**没有**任何 addFushiClientUrl——所以文案里不能
        // 出现「已保存该地址」那半句（那是手动路径才成立的承诺）。
        _showSnackBar(
          context,
          '${device.name}: '
          '${_pingFailureMessage(outcome.failure, addressSaved: false)}',
        );
        return;
      }
      // 探明是 https 端点却不支持 v2：同样不能拿明文 v1 去敲，只能如实说版本过旧。
      if (probe != null && probe.baseUrl.startsWith('https://')) {
        _showSnackBar(context, '${device.name}: ${t.sync_pair_unavailable}');
        return;
      }
      // 旧版 host：无 /api/ping 或不支持 v2 → v1 明文配对老路径（行为零变化）。
      // 已探明端点时用探明的 baseUrl，不再盲信硬编码 http 的 webDavUrl。
      await _pairLegacyV1(
        probe?.baseUrl ?? device.webDavUrl,
        device,
        repo,
        state,
        hostId: probe?.ping.hostId,
      );
    } finally {
      if (mounted) setState(() => _pairingUrl = null);
      // Single source of truth bumped → client-config widget reloads URL + token.
      state.reloadClientConfig();
      widget.settingsContext.refresh();
    }
  }

  /// v1 明文配对（旧版 host 兼容路径，与 v2 化前的实现一致）：直接 POST
  /// /api/pair 等 host 审批发 token。仅在对端不支持 v2 时走到。
  Future<void> _pairLegacyV1(
    String baseUrl,
    FushiDevice device,
    SyncRepository repo,
    _SyncSettingsState state, {
    String? hostId,
  }) async {
    // Always record the address (deduped) so the user keeps the URL even if
    // the host declines and they fall back to pasting the token.
    await repo.addFushiClientUrl(baseUrl);
    // A client connection now exists → lock this device out of server mode.
    state.setHasClientConnection(true);
    // 地址归属闸：v1 签发方报不出（或报了不同的）hostId，证明不了自己是这条地址
    // 原来那台 host——已归组的地址必须用户确认才改归属，否则 token 会写进旧组。
    final _AddressOwnerDecision? owner = await _ensureAddressOwnerConfirmed(
      baseUrl,
      hostId,
    );
    if (!mounted || owner == null) return;

    String message;
    try {
      // v1 只有老 host：签发前用这条地址的旧凭据做一次带鉴权请求取证（a）——POST
      // /api/pair 一旦签发，同一台 host 上的旧凭据可能已作废，事后就问不出来了。
      final String? previous = await interconnectPreviousCredential(
        repo,
        baseUrl,
        reassignOwner: owner.reassign,
      );
      // v1 只走明文：没有钉扎指纹。
      final bool proven =
          previous != null &&
          await probeInterconnectRouteCredential(
            InterconnectRoute(baseUrl: baseUrl, token: previous),
          );
      final http.Response resp = await http
          .post(
            Uri.parse('$baseUrl/api/pair'),
            headers: <String, String>{'Content-Type': 'application/json'},
            body: jsonEncode(<String, String>{
              'name': await _localDeviceName(),
            }),
          )
          // Outlast the host's 60s approval window so its auto-deny 403 reaches
          // us instead of us timing out first.
          .timeout(const Duration(seconds: 65));
      if (resp.statusCode == 200) {
        // host 的配对回包过网络（不可信数据）：形状不符经 parseUntrusted 抛 FormatException，
        // 由下面的 on Exception 按配对失败处理。
        final String? token = parseUntrusted(
          'pair reply',
          jsonDecode(resp.body),
          (Object? body) => (body! as Map<String, Object?>)['token'] as String?,
        );
        if (token != null && token.isNotEmpty) {
          // BUG-1550：v1 老路径同样把凭据落在这条地址上（理由见 _onPairSuccess）。
          await repo.setFushiClientTokenForUrl(
            baseUrl,
            token,
            hostId: hostId,
            reassignOwner: owner.reassign,
            evidence: interconnectIssueEvidence(previous, proven: proven),
          );
          await _reconcileAfterAddressReassign(baseUrl, owner);
          // BUG-1693：与 v2 路径一致——拿到 token（配对成功）才落「互联已启用」。
          await state.setInterconnectEnabled(true);
          message = t.sync_pair_success;
        } else {
          message = t.sync_pair_failed;
        }
      } else if (resp.statusCode == 403) {
        message = _pairDeniedMessage(resp.body);
      } else {
        message = t.sync_pair_failed;
      }
    } on InterconnectAddressOwnerConflict catch (e, stack) {
      ErrorLogService.instance.log('LanDiscovery.pair:$baseUrl', e, stack);
      message = t.sync_pair_address_owner_conflict;
    } on Exception catch (e, stack) {
      // Pairing probe failed (no server/timeout/declined). Keep the URL; record
      // why instead of swallowing.
      ErrorLogService.instance.log('LanDiscovery.pair:$baseUrl', e, stack);
      message = t.sync_pair_failed;
    }
    if (mounted) _showSnackBar(context, '${device.name}: $message');
  }

  /// Tell a 403 apart: a peer that explicitly declined ({"reason":"declined"})
  /// vs one with no approval handler / older build ({"reason":"unavailable"} or
  /// a plain-text body), so the user isn't told "declined" when the peer simply
  /// can't prompt. A token-less reply that somehow returns 200 is handled above.
  String _pairDeniedMessage(String body) {
    try {
      final dynamic decoded = jsonDecode(body);
      if (decoded is Map && decoded['reason'] == 'declined') {
        return t.sync_pair_denied;
      }
      // BUG-1555：host 对本会话强制 PIN，而 v1 根本没有 PIN 环节 → 直接拒。
      // 说清楚是「对方需要升级」，别让用户以为是对方手动拒了自己。
      if (decoded is Map && decoded['reason'] == 'upgrade_required') {
        return t.sync_pair_upgrade_required;
      }
    } catch (_) {
      /* older peers reply with a plain-text 403 body */
    }
    return t.sync_pair_unavailable;
  }

  @override
  Widget build(BuildContext context) {
    // 两种角色可以并存：本机当主机时照样能连发现到的设备，不上锁。
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                t.sync_lan_discovery,
                style: settingsInlineSubheadStyle(context),
              ),
              const Spacer(),
              if (_scanning)
                SizedBox(
                  width: 16,
                  height: 16,
                  child: adaptiveIndicator(context: context, strokeWidth: 2),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (_scanFailed)
            _InterconnectInlineNotice(
              icon: FushiIcons.error,
              message: t.sync_lan_scan_failed,
              tone: FushiCardTone.error,
            )
          else if (_devices.isEmpty)
            _InterconnectInlineNotice(
              icon: _scanning ? FushiIcons.wifi : FushiIcons.searchOff,
              message: t.sync_lan_no_devices,
            ),
          // M3E 分段卡片列表：发现到的每台设备一格，错峰进场。
          if (_devices.isNotEmpty)
            FushiGroupedList(
              children: <Widget>[
                for (int i = 0; i < _devices.length; i++)
                  _lanDeviceRow(context, i, _devices[i]),
              ],
            ),
        ],
      ),
    );
  }

  Widget _lanDeviceRow(BuildContext context, int index, FushiDevice device) {
    return FushiStaggeredEntrance(
      key: ValueKey<String>(device.webDavUrl),
      index: index,
      child: FushiListItem(
        leading: FushiListLeadingIcon(
          FushiIcons.devices,
          tone: _pairingUrl == device.webDavUrl
              ? FushiCardTone.primary
              : FushiCardTone.secondary,
        ),
        // BUG-1184：发现到的设备名 + WebDAV URL 都可能超出窄屏一行。
        titleMaxLines: 2,
        title: Text(device.name),
        subtitle: Text(device.webDavUrl),
        trailing: _pairingUrl == device.webDavUrl
            ? SizedBox(
                width: 18,
                height: 18,
                child: adaptiveIndicator(context: context, strokeWidth: 2),
              )
            : null,
        minHeight: 52,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        // Disable taps while a pairing is running.
        onTap: _pairingUrl != null ? null : () => _connectToDevice(device),
      ),
    );
  }
}

// ── 用互联做备份后端 ────────────────────────────────────────────────
//
// 互联从「互斥的 backendType==fushiServer 单选」解耦成独立开关（PR#223）之后，
// 后端选择器不再列出互联（[_isBackendSelectable] 对 fushiServer 返回 false），
// 于是「备份/同步写到已配对设备而不是云盘」这条路径整个从 UI 上消失了——能力还在
// （[resolveSyncBackend] 仍把 fushiServer 解析成 [InterconnectSyncBackend]），只是
// 没有入口。这一行把入口放回互联自己的分类里：一个动作，把云备份通道指向对端主机。
//
// 退路：[_selectableBackends] 恒把当前值插回选项列表，所以设成互联之后，「同步与
// 备份」的后端选择器里仍能选回 Google Drive / WebDAV 等，不是单向门。
/// 互联「配置文件」（Profile）搬运的方向。
enum _ProfileTransferDirection { upload, download }

/// 互联页的「上传配置 / 下载配置」动作行。
///
/// 与云通道那四行（[_AssetTransferWidget]）刻意**不共用**实现：那套跑的是
/// `runManualAssetTransfer`，而它明确跳过互联通道（只服务云备份后端）。这条是互联
/// 专属的一次性动作，直接打 host 的 `/api/interconnect/profile`。
///
/// 语义：
///   * 上传 = 把本机**当前激活** Profile 的分享 JSON 推给 host，在对端落成一份**新**
///     Profile（绝不覆盖对端任何既有配置）；
///   * 下载 = 取 host 当前激活 Profile，在本机同样落成一份**新** Profile，用户自己
///     去「配置管理」里切过去才生效。
///
/// 两个方向都要求 host 开着「允许已配对设备读写本机配置」，且会话是 pinned HTTPS ——
/// 不满足时 client 侧拿到的分别是 403（如实报原因）与 null（报「对端不提供」）。
class _InterconnectProfileTransferWidget extends StatefulWidget {
  const _InterconnectProfileTransferWidget({
    required this.settingsContext,
    required this.direction,
  });

  final SettingsContext settingsContext;
  final _ProfileTransferDirection direction;

  @override
  State<_InterconnectProfileTransferWidget> createState() =>
      _InterconnectProfileTransferWidgetState();
}

class _InterconnectProfileTransferWidgetState
    extends State<_InterconnectProfileTransferWidget> {
  bool _busy = false;

  bool get _isUpload => widget.direction == _ProfileTransferDirection.upload;

  Future<void> _run() async {
    if (_busy) return;
    setState(() => _busy = true);
    final AppModel appModel = widget.settingsContext.appModel;
    try {
      if (!await SyncRepository(
        appModel.database,
      ).hasPairedInterconnectCredentials()) {
        if (!mounted) return;
        _showSnackBar(context, t.sync_err_not_paired);
        return;
      }
      // 与 CLI（config run interconnect.profile_upload|download）同一对函数。
      final String? name = _isUpload
          ? await uploadInterconnectProfile(appModel)
          : await downloadInterconnectProfile(widget.settingsContext);
      if (!mounted) return;
      if (name == null) {
        // null = 对端不提供此能力（老 host / 未接线 / 明文会话本地短路），与
        // 「对端明确拒绝」（403，走 catch）是两回事，文案也不同。
        _showSnackBar(context, t.interconnect_profile_unsupported);
        return;
      }
      _showSnackBar(
        context,
        _isUpload
            ? t.interconnect_profile_uploaded(name: name)
            : t.interconnect_profile_downloaded(name: name),
      );
      // 下载已切到新配置：设置页自己也按新配置重建（与配置选择器切换后同一做法）。
      if (!_isUpload) widget.settingsContext.refresh();
    } on SyncAuthError catch (e, stack) {
      if (e.kind == SyncAuthFailureKind.pairingNotConfigured) {
        if (!mounted) return;
        _showSnackBar(context, t.sync_err_not_paired);
        return;
      }
      ErrorLogService.instance.log('Interconnect.profileTransfer', e, stack);
      if (!mounted) return;
      _showSnackBar(
        context,
        t.interconnect_profile_failed(message: friendlySyncErrorDetail(e)),
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('Interconnect.profileTransfer', e, stack);
      if (!mounted) return;
      // 走统一的友好错误翻译（对端探不到 / 认证失败 / host 关着开关都在这条线上），
      // 不把裸异常 toString 上屏。
      _showSnackBar(
        context,
        t.interconnect_profile_failed(message: friendlySyncErrorDetail(e)),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AdaptiveSettingsRow(
      title: _isUpload
          ? t.interconnect_profile_upload
          : t.interconnect_profile_download,
      subtitle: _isUpload
          ? t.interconnect_profile_upload_desc
          : t.interconnect_profile_download_desc,
      icon: FushiIcons.restoreBackup,
      controlBelow: true,
      // 行级 onTap 让本行注册成焦点目标（方向导航 / 手柄 A 能触发），与
      // [_AssetTransferWidget] 同因（BUG-016）。
      onTap: _busy ? null : _run,
      trailing: _busy
          ? const SizedBox(
              width: 20,
              height: 20,
              child: FushiCircularProgressIndicator(strokeWidth: 2),
            )
          : FushiFilledButton.tonal(
              onPressed: _run,
              child: Text(
                _isUpload
                    ? t.sync_asset_upload_action
                    : t.sync_asset_download_action,
              ),
            ),
    );
  }
}

/// 把云备份后端切成「互联」（互联页「用互联做备份后端」按钮与
/// `config run interconnect.backup_backend` 共用）。已经是互联时不动；没有已配对的
/// host 时抛 [StateError]（按钮此时置灰）。失败时把内存态按库里真值重读再抛出。
Future<SyncBackendType> useInterconnectAsBackupBackend(
  SettingsContext settings,
) async {
  final _SyncSettingsState state = _syncSettings(settings);
  final SyncRepository repo = SyncRepository(settings.appModel.database);
  final SyncBackendType previous = await repo.getBackendType();
  if (previous == SyncBackendType.fushiServer) {
    state.backendType = previous;
    return previous;
  }
  if ((await repo.getHostIdentityBook()).rows.isEmpty) {
    throw StateError(t.interconnect_backup_backend_needs_pairing);
  }
  try {
    await applyBackupBackendChange(
      repo,
      previous: previous,
      next: SyncBackendType.fushiServer,
    );
    state.backendType = SyncBackendType.fushiServer;
    return SyncBackendType.fushiServer;
  } catch (e, stack) {
    // BUG-1563：[applyBackupBackendChange] 会连写多个偏好（切后端 + 清上一后端的
    // root/cache），中途抛异常时库里已经半写、内存态却还是旧值——真值回库里重读，
    // 让 UI 与库一致。
    ErrorLogService.instance.log('Interconnect.useAsBackupBackend', e, stack);
    state.backendType = await repo.getBackendType();
    rethrow;
  } finally {
    // 同步分类的后端选择器 / 凭据区都按 backendType 门控，刷新让它们立刻跟上。
    settings.refresh();
  }
}

class _InterconnectBackupBackendWidget extends StatefulWidget {
  const _InterconnectBackupBackendWidget({required this.settingsContext});
  final SettingsContext settingsContext;

  @override
  State<_InterconnectBackupBackendWidget> createState() =>
      _InterconnectBackupBackendWidgetState();
}

class _InterconnectBackupBackendWidgetState
    extends State<_InterconnectBackupBackendWidget>
    with StateResourceScope<_InterconnectBackupBackendWidget> {
  bool _busy = false;

  _SyncSettingsState get _state => _syncSettings(widget.settingsContext);

  @override
  void initState() {
    super.initState();
    // 同页配对成功后 hasClientConnection 才翻 true（roleRevision 通知），按钮据此解禁；
    // 不听就会停在「请先连接一台设备」直到重开页面。
    listenTo(_state.roleRevision, _onRoleRevision);
  }

  void _onRoleRevision() {
    if (mounted) setState(() {});
  }

  Future<void> _useInterconnectAsBackend() async {
    if (_state.backendType == SyncBackendType.fushiServer) return;
    setState(() => _busy = true);
    try {
      await useInterconnectAsBackupBackend(widget.settingsContext);
      if (!mounted) return;
      _showSnackBar(context, t.interconnect_backup_backend_active);
    } catch (e) {
      if (!mounted) return;
      // BUG-1693：走统一的友好错误翻译（对端全部探不到 → SyncPeerUnreachableError
      // → 「无法连接配对设备」），不再把裸异常 toString 直接上屏。
      _showSnackBar(context, t.sync_error(message: friendlySyncErrorDetail(e)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final _SyncSettingsState state = _state;
    final bool active = state.backendType == SyncBackendType.fushiServer;
    final bool paired = state.hasClientConnection;
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AdaptiveSettingsRow(
            title: t.interconnect_backup_backend,
            subtitle: active
                ? t.interconnect_backup_backend_active
                : (paired
                      ? t.interconnect_backup_backend_hint
                      : t.interconnect_backup_backend_needs_pairing),
            icon: FushiIcons.backup,
          ),
          Text(
            t.interconnect_backup_backend_current(
              backend: _backendLabel(state.backendType),
            ),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (!active) ...<Widget>[
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[
                FushiFilledButton.tonal(
                  onPressed: (paired && !_busy)
                      ? _useInterconnectAsBackend
                      : null,
                  child: Text(t.interconnect_backup_backend_apply),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// ── 配对弹窗（手动 IP / LAN 发现 / 扫码 / 深链共用）────────────────────

/// 地址归属闸的结论：[reassign] = 写 token 时让这一行脱离 [previousHostId] 的组。
final class _AddressOwnerDecision {
  const _AddressOwnerDecision.keep() : reassign = false, previousHostId = null;
  const _AddressOwnerDecision.reassignFrom(String this.previousHostId)
    : reassign = true;

  final bool reassign;
  final String? previousHostId;
}

/// BUG-1553：把 client 的机器可读 reason 翻成人话。此前只认三个 reason，
/// 限速 / TLS 指纹不符 / 超时统统落进 default 的「配对失败」——用户被 host 锁了
/// 15 分钟却看不出来，只会一遍遍重试；证书不符这种安全事件也说成一样的话。
String interconnectPairFailureMessage(String reason) {
  switch (reason) {
    case 'pin':
      return t.sync_pair_pin_wrong;
    case 'declined':
      return t.sync_pair_denied;
    case 'unavailable':
      return t.sync_pair_unavailable;
    case 'rate_limited':
      return t.sync_pair_rate_limited;
    case 'tls':
      return t.sync_pair_tls_failed;
    case 'timeout':
      return t.sync_pair_timeout;
    case 'expired':
      // BUG-1556：会话超时与「对端拒绝」不是一回事——前者重试就行，
      // 后者再试多少次都白搭。
      return t.sync_pair_expired;
    case 'unreachable':
      // 链接配对：链接里没有一条地址可达（超时 / 连接被拒）。
      return t.sync_pair_link_unreachable;
    case 'host_mismatch':
      // 链接配对：有地址能连通，但响应的不是链接里那台 host。
      return t.sync_pair_link_host_mismatch;
    case 'fingerprint_changed':
      return t.sync_pair_fingerprint_changed;
    case 'address_owner_conflict':
      return t.sync_pair_address_owner_conflict;
    default:
      return t.sync_pair_failed;
  }
}

/// 第一重确认弹窗：展示要连接的设备身份（名 + 指纹 + 可选地址），让用户核对后再
/// 继续。设置页手动配对与扫码 / 深链配对共用（深链可能来自任何网页，必须确认）。
Future<bool> confirmInterconnectPairIdentity(
  BuildContext context, {
  String? deviceName,
  String? fingerprint,
  String? address,
}) async {
  final bool? ok = await showAppDialog<bool>(
    context: context,
    builder: (BuildContext ctx) {
      final FushiDesignTokens tokens = FushiDesignTokens.of(ctx);
      return FushiDialogFrame(
        maxWidth: 460,
        insetPadding: EdgeInsets.symmetric(
          horizontal: tokens.spacing.card,
          vertical: tokens.spacing.card,
        ),
        scrollable: false,
        child: FushiModalSheetFrame(
          title: t.sync_pair_confirm_identity_title,
          leadingIcon: FushiIcons.verified,
          scrollable: true,
          bodyPadding: EdgeInsets.fromLTRB(
            tokens.spacing.card,
            0,
            tokens.spacing.card,
            tokens.spacing.gap,
          ),
          footerPadding: EdgeInsets.fromLTRB(
            tokens.spacing.card,
            tokens.spacing.gap,
            tokens.spacing.card,
            tokens.spacing.card,
          ),
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                t.sync_pair_confirm_identity_body(
                  device: (deviceName != null && deviceName.trim().isNotEmpty)
                      ? deviceName
                      : t.sync_pair_unknown_device,
                ),
              ),
              if (address != null && address.isNotEmpty) ...<Widget>[
                SizedBox(height: tokens.spacing.gap),
                _InterconnectSecretCard(text: address),
              ],
              if (fingerprint != null && fingerprint.isNotEmpty) ...<Widget>[
                SizedBox(height: tokens.spacing.gap),
                Text(
                  t.sync_pair_fingerprint_label,
                  style: Theme.of(ctx).textTheme.labelSmall,
                ),
                const SizedBox(height: 4),
                _InterconnectSecretCard(
                  text: fingerprint,
                  tone: FushiCardTone.primary,
                ),
              ],
            ],
          ),
          footer: Wrap(
            alignment: WrapAlignment.end,
            spacing: tokens.spacing.gap,
            children: <Widget>[
              adaptiveDialogAction(
                context: ctx,
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(t.dialog_cancel),
              ),
              adaptiveDialogAction(
                context: ctx,
                isDefaultAction: true,
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(t.sync_pair_continue),
              ),
            ],
          ),
        ),
      );
    },
  );
  return ok ?? false;
}

/// 第二重确认弹窗：收 host 屏幕显示的 6 位 PIN。返回 null=取消；空串=免 PIN 继续。
Future<String?> promptInterconnectPairPin(BuildContext context) {
  return showAppDialog<String>(
    context: context,
    builder: (BuildContext _) => _InterconnectTextPromptDialog(
      title: t.sync_pair_enter_pin_title,
      leadingIcon: FushiIcons.key,
      message: t.sync_pair_enter_pin_body,
      labelText: t.sync_pair_enter_pin_title,
      keyboardType: TextInputType.number,
      // M3E 大号等宽数字输入：PIN 逐位对照 host 屏幕。
      fieldSize: FushiInputSize.large,
      fieldStyle: (BuildContext c) => c
          .fushiType
          .headlineSmallEmphasized
          .tabular
          .copyWith(letterSpacing: 6),
      confirmLabel: t.sync_pair_continue,
    ),
  );
}

/// 互联的单行输入弹窗（手输地址 / PIN / 粘贴配对链接）。
///
/// BUG-4221：输入框控制器归弹窗自己的 State 持有，路由真正移除时才释放。此前调用方
/// 在 `await showAppDialog` 返回后立刻 `dispose()`，而弹窗此刻还在播关闭动画、输入框
/// 仍在重建，撞上「控制器已释放」异常并拖垮元素树，配对一成功就红屏
/// （`_dependents.isEmpty`）。
class _InterconnectTextPromptDialog extends StatefulWidget {
  const _InterconnectTextPromptDialog({
    required this.title,
    required this.leadingIcon,
    required this.confirmLabel,
    this.message,
    this.initialText = '',
    this.labelText,
    this.hintText,
    this.keyboardType = TextInputType.text,
    this.autofocus = false,
    this.fieldSize,
    this.fieldStyle,
    this.trim = true,
    this.maxWidth = 420,
  });

  final String title;
  final IconData leadingIcon;
  final String confirmLabel;
  final String? message;
  final String initialText;
  final String? labelText;
  final String? hintText;
  final TextInputType keyboardType;
  final bool autofocus;
  final FushiInputSize? fieldSize;
  final TextStyle Function(BuildContext context)? fieldStyle;

  /// 确认时是否去掉首尾空白（粘贴配对链接保留原文交给解析器）。
  final bool trim;
  final double maxWidth;

  @override
  State<_InterconnectTextPromptDialog> createState() =>
      _InterconnectTextPromptDialogState();
}

class _InterconnectTextPromptDialogState
    extends State<_InterconnectTextPromptDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Widget field = FushiTextField(
      controller: _controller,
      labelText: widget.labelText,
      hintText: widget.hintText,
      keyboardType: widget.keyboardType,
      autofocus: widget.autofocus,
      size: widget.fieldSize,
      style: widget.fieldStyle?.call(context),
    );
    final String? message = widget.message;
    return FushiDialogFrame(
      maxWidth: widget.maxWidth,
      insetPadding: EdgeInsets.symmetric(
        horizontal: tokens.spacing.card,
        vertical: tokens.spacing.card,
      ),
      scrollable: false,
      child: FushiModalSheetFrame(
        title: widget.title,
        leadingIcon: widget.leadingIcon,
        scrollable: true,
        bodyPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          0,
          tokens.spacing.card,
          tokens.spacing.gap,
        ),
        footerPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          tokens.spacing.gap,
          tokens.spacing.card,
          tokens.spacing.card,
        ),
        body: message == null
            ? field
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(message),
                  SizedBox(height: tokens.spacing.gap),
                  field,
                ],
              ),
        footer: Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.spacing.gap,
          children: <Widget>[
            adaptiveDialogAction(
              context: context,
              onPressed: () => Navigator.pop(context),
              child: Text(t.dialog_cancel),
            ),
            adaptiveDialogAction(
              context: context,
              isDefaultAction: true,
              onPressed: () => Navigator.pop(
                context,
                widget.trim ? _controller.text.trim() : _controller.text,
              ),
              child: Text(widget.confirmLabel),
            ),
          ],
        ),
      ),
    );
  }
}
