part of '../sync_settings_schema.dart';

// ── 扫码 / 深链 / NFC 配对 UI（docs/specs/2026-09-28-interconnect-remote-reach.md §4）
//
// 设置页与根级深链处理（main.dart 的 `fushi://pair`）共用本文件的入口。编排本身
// 在 `interconnect_link_pairing.dart`，这里只管弹窗、扫码页与 NFC 通道。

/// 地址归属闸的确认框：[address] 记在 [ownerLabel] 名下，但此刻在这个地址上应答
/// 的是另一台设备。确认 = 这一个地址脱离旧设备、作为新设备配对；旧设备的其余地址
/// 不动。取消 / 关闭 = 中止配对。
Future<bool> confirmInterconnectAddressReassign(
  BuildContext context, {
  required String address,
  required String ownerLabel,
}) => showFushiConfirmDialog(
  context: context,
  title: t.sync_pair_address_owner_title,
  message: t.sync_pair_address_owner_body(address: address, device: ownerLabel),
  confirmLabel: t.sync_pair_address_owner_confirm,
  icon: FushiIcons.devices,
);

/// 归属确认框里旧设备的称呼：本行或同组的展示名，都没有就退回那条地址。
String interconnectAddressOwnerLabel(
  HostIdentityBook<FushiClientUrl> book,
  FushiClientUrl owner,
) => interconnectPeerRowName(book, owner) ?? owner.url;

/// 本机能否用相机扫配对二维码。桌面通常是出示二维码的一方，Mac 用「粘贴配对链接」。
bool get interconnectPairQrScanSupported =>
    !kIsWeb && (Platform.isAndroid || Platform.isIOS);

/// 本机能否把配对链接写进 NFC 贴纸（Android 原生通道；iOS 只能读不能写贴纸
/// 以外的场景且需额外 entitlement，不做）。
bool get interconnectPairNfcWriteSupported => !kIsWeb && Platform.isAndroid;

/// 与 `ChannelNames.NFC_TAG_WRITER`（`NfcTagWriterChannelHandler.java`）同名，
/// 方法名 / 参数名是跨语言契约。
const MethodChannel _interconnectNfcChannel = MethodChannel(
  'app.fushi.reader/nfc_tag_writer',
);

/// 按链接配对的完整交互：确认身份（链接可能来自任何网页，**必须**用户确认）→
/// 配对 → 提示结果。返回是否配对成功。
Future<bool> runInterconnectLinkPairingFlow(
  BuildContext context,
  AppModel appModel,
  FushiPairLink link,
) async {
  final String address = link.addresses
      .where(
        (InterconnectHostAddress a) => a.kind != InterconnectAddressKind.p2p,
      )
      .map((InterconnectHostAddress a) => a.url)
      .join('\n');
  final bool confirmed = await confirmInterconnectPairIdentity(
    context,
    deviceName: link.deviceName,
    fingerprint: link.fingerprint,
    address: address,
  );
  if (!confirmed || !context.mounted) return false;
  final SyncRepository repo = SyncRepository(appModel.database);
  final InterconnectLinkPairingResult result = await pairWithInterconnectLink(
    repo: repo,
    link: link,
    localDeviceName: await resolveInterconnectDeviceName(
      appModel.platformServices.deviceInfo,
    ),
    pinProvider: () async =>
        context.mounted ? promptInterconnectPairPin(context) : null,
    confirmAddressReassign: (FushiClientUrl owner) async {
      final HostIdentityBook<FushiClientUrl> book = await repo
          .getHostIdentityBook();
      if (!context.mounted) return false;
      return confirmInterconnectAddressReassign(
        context,
        address: owner.url,
        ownerLabel: interconnectAddressOwnerLabel(book, owner),
      );
    },
  );
  if (result case InterconnectLinkPaired(
    :final String baseUrl,
    reassignedFromHostId: final String previousHostId?,
  )) {
    await reconcileDownloadExecutionHostAfterReassign(
      appModel.prefsRepo,
      await repo.getHostIdentityBook(),
      url: baseUrl,
      previousHostId: previousHostId,
    );
  }
  if (!context.mounted) return result is InterconnectLinkPaired;
  switch (result) {
    case InterconnectLinkPaired():
      _showSnackBar(context, t.sync_pair_success);
      return true;
    case InterconnectLinkPairingFailed(:final String reason):
      if (reason != 'cancelled') {
        _showSnackBar(context, interconnectPairFailureMessage(reason));
      }
      return false;
  }
}

/// host 侧：显示一次性配对二维码（含复制链接）。关闭即作废票据。
Future<void> showInterconnectPairQrDialog(
  BuildContext context,
  FushiSyncServerController controller,
) async {
  final FushiPairLink? link = await controller.createPairLink();
  if (!context.mounted) return;
  if (link == null) {
    _showSnackBar(context, t.sync_pair_qr_unavailable);
    return;
  }
  if (link.addresses.isEmpty) {
    controller.revokePairTicket();
    _showSnackBar(context, t.sync_pair_qr_no_address);
    return;
  }
  final String uri = link.toUri();
  try {
    await showAppDialog<void>(
      context: context,
      builder: (BuildContext ctx) {
        final FushiDesignTokens tokens = FushiDesignTokens.of(ctx);
        return FushiDialogFrame(
          maxWidth: 420,
          insetPadding: EdgeInsets.all(tokens.spacing.card),
          scrollable: false,
          child: FushiModalSheetFrame(
            title: t.sync_pair_qr_title,
            scrollable: true,
            bodyPadding: EdgeInsets.fromLTRB(
              tokens.spacing.card,
              0,
              tokens.spacing.card,
              tokens.spacing.gap,
            ),
            footerPadding: EdgeInsets.all(tokens.spacing.card),
            body: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                // 二维码恒为白底黑码：深色主题下反色的码很多相机扫不出。
                // 白底卡片带圆角（M3E 卡片 20 / Apple 16），不再是直角白方块
                // 突兀地贴在圆角面板里；进场走 spatial 弹簧放大（减弱动态效果
                // / 墨水屏下时长归零、瞬间到位）。
                TweenAnimationBuilder<double>(
                  tween: Tween<double>(begin: 0.85, end: 1),
                  duration: ctx.fushiMotion.spatialDefault.duration,
                  curve: ctx.fushiMotion.spatialDefault.curve,
                  builder: (BuildContext _, double scale, Widget? child) =>
                      Transform.scale(scale: scale, child: child),
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(
                        isGlassDesign(ctx) ? 16 : FushiM3eShape.card,
                      ),
                    ),
                    padding: const EdgeInsets.all(12),
                    child: QrImageView(
                      data: uri,
                      size: 240,
                      backgroundColor: Colors.white,
                      errorCorrectionLevel: QrErrorCorrectLevel.M,
                    ),
                  ),
                ),
                SizedBox(height: tokens.spacing.gap),
                // 本机设备名：M3E tonal 色块，告诉对方扫的是哪台主机。
                if (link.deviceName != null)
                  Center(
                    child: _InterconnectStatusPill(
                      icon: FushiIcons.devices,
                      label: link.deviceName!,
                      tone: FushiCardTone.primary,
                    ),
                  ),
                const SizedBox(height: 8),
                Text(t.sync_pair_qr_hint, textAlign: TextAlign.center),
              ],
            ),
            footer: Wrap(
              alignment: WrapAlignment.end,
              spacing: tokens.spacing.gap,
              children: <Widget>[
                adaptiveDialogAction(
                  context: ctx,
                  onPressed: () {
                    FlutterClipboard.copy(uri);
                    _showSnackBar(ctx, t.sync_pair_link_copied);
                  },
                  child: Text(t.sync_pair_link_copy),
                ),
                adaptiveDialogAction(
                  context: ctx,
                  isDefaultAction: true,
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(t.dialog_close),
                ),
              ],
            ),
          ),
        );
      },
    );
  } finally {
    controller.revokePairTicket();
  }
}

/// 粘贴配对链接。取消 → null；不是配对链接 → 提示并返回 null。
Future<FushiPairLink?> promptInterconnectPairLinkPaste(
  BuildContext context,
) async {
  final String? raw = await showAppDialog<String>(
    context: context,
    builder: (BuildContext _) => _InterconnectTextPromptDialog(
      title: t.sync_pair_link_paste,
      leadingIcon: FushiIcons.link,
      labelText: 'fushi://pair?…',
      autofocus: true,
      trim: false,
      maxWidth: 460,
      confirmLabel: t.sync_pair_continue,
    ),
  );
  if (raw == null || !context.mounted) return null;
  final FushiPairLink? link = FushiPairLink.tryParse(raw);
  if (link == null) _showSnackBar(context, t.sync_pair_link_invalid);
  return link;
}

/// 相机扫配对二维码（Android / iOS）。取消 → null。扫到的不是配对链接会继续扫，
/// 不把用户踢出去。
Future<FushiPairLink?> scanInterconnectPairQr(BuildContext context) {
  return Navigator.of(context).push<FushiPairLink>(
    MaterialPageRoute<FushiPairLink>(
      builder: (BuildContext ctx) => const _InterconnectPairScanPage(),
    ),
  );
}

class _InterconnectPairScanPage extends StatefulWidget {
  const _InterconnectPairScanPage();

  @override
  State<_InterconnectPairScanPage> createState() =>
      _InterconnectPairScanPageState();
}

class _InterconnectPairScanPageState extends State<_InterconnectPairScanPage> {
  bool _done = false;

  void _onDetect(BarcodeCapture capture) {
    if (_done) return;
    for (final Barcode code in capture.barcodes) {
      final FushiPairLink? link = FushiPairLink.tryParse(code.rawValue);
      if (link == null) continue;
      _done = true;
      Navigator.of(context).pop(link);
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    // M3E 页面壳：浮动页头 + 相机取景；相机不可用时出 error tonal 占位。
    return FushiPageScaffold(
      title: t.sync_pair_scan,
      // 相机取景是定高画布、没有可滚到页头底下的内容；页头标题直接写在页面上，
      // 叠在实时取景画面上读不清，所以页头与取景上下排。
      extendBodyBehindHeader: false,
      body: MobileScanner(
        onDetect: _onDetect,
        errorBuilder: (BuildContext ctx, MobileScannerException error) =>
            Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: FushiPlaceholderMessage(
                  icon: FushiIcons.error,
                  message: t.sync_pair_scan_failed,
                  tone: FushiPlaceholderTone.error,
                ),
              ),
            ),
      ),
    );
  }
}

/// 从本机候选列表为一台 host 组装**不带票据**的链接（写 NFC 贴纸用）：贴纸是长期
/// 物，只存地址与指纹；碰贴纸配对仍需 host 审批（非 LAN 还要 PIN）。
FushiPairLink? interconnectStickerLinkFor(
  HostIdentityBook<FushiClientUrl> book,
  FushiClientUrl host,
) {
  final HostIdentity? identity = book.identityOf(host);
  if (identity is! HostIdIdentity) return null;
  final List<FushiClientUrl> group = book.membersOf(identity);
  String? fingerprint;
  for (final FushiClientUrl u in group) {
    final String? fp = u.fingerprintSha256;
    if (fp != null && fp.isNotEmpty) fingerprint = fp;
  }
  return FushiPairLink(
    hostId: identity.hostId,
    deviceName: host.deviceName,
    fingerprint: fingerprint,
    addresses: <InterconnectHostAddress>[
      for (final FushiClientUrl u in group)
        InterconnectHostAddress(
          url: u.url,
          kind: _kindForRank(interconnectEntryRank(u)),
        ),
    ],
  );
}

InterconnectAddressKind _kindForRank(int rank) => switch (rank) {
  0 => InterconnectAddressKind.lan,
  1 => InterconnectAddressKind.ipv6,
  2 => InterconnectAddressKind.overlay,
  4 => InterconnectAddressKind.p2p,
  _ => InterconnectAddressKind.public,
};

/// 原生侧写贴纸的结果（`writeUri` 的返回值，跨语言契约）。
enum InterconnectNfcWriteOutcome { locked, written, failed }

/// 把 `writeUri` 的原生返回值映射成结果；未知值一律按失败处理。
InterconnectNfcWriteOutcome parseInterconnectNfcWriteOutcome(Object? raw) =>
    switch (raw) {
      'locked' => InterconnectNfcWriteOutcome.locked,
      'written' => InterconnectNfcWriteOutcome.written,
      _ => InterconnectNfcWriteOutcome.failed,
    };

/// 写完后给用户的提示。要求锁定却只写入（芯片不支持只读）必须如实说，不能
/// 让用户以为贴纸已经防改写了。
String interconnectNfcWriteMessage(
  InterconnectNfcWriteOutcome outcome, {
  required bool lockRequested,
}) => switch (outcome) {
  InterconnectNfcWriteOutcome.locked => t.sync_pair_nfc_written_locked,
  InterconnectNfcWriteOutcome.written when lockRequested =>
    t.sync_pair_nfc_lock_unsupported,
  InterconnectNfcWriteOutcome.written => t.sync_pair_nfc_written,
  InterconnectNfcWriteOutcome.failed => t.sync_pair_nfc_failed,
};

/// 写入前问一次要不要锁定。锁定不可撤销：能挡住别人把贴纸改写成恶意链接，但
/// 本机地址或证书一变贴纸就作废，所以默认不锁，由用户决定。取消返回 null。
Future<bool?> _promptInterconnectNfcLock(BuildContext context) {
  bool lock = false;
  return showAppDialog<bool>(
    context: context,
    builder: (BuildContext ctx) {
      final FushiDesignTokens tokens = FushiDesignTokens.of(ctx);
      return StatefulBuilder(
        builder: (BuildContext ctx, StateSetter setState) => FushiDialogFrame(
          maxWidth: 460,
          insetPadding: EdgeInsets.symmetric(
            horizontal: tokens.spacing.card,
            vertical: tokens.spacing.card,
          ),
          scrollable: false,
          child: FushiModalSheetFrame(
            title: t.sync_pair_nfc_write,
            leadingIcon: FushiIcons.touch,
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
                Row(
                  children: <Widget>[
                    Expanded(child: Text(t.sync_pair_nfc_lock)),
                    adaptiveSwitch(
                      context: ctx,
                      value: lock,
                      onChanged: (bool v) => setState(() => lock = v),
                    ),
                  ],
                ),
                SizedBox(height: tokens.spacing.gap),
                // 锁定不可撤销：M3E tonal 提示块（锁定时换 error 色块强调）。
                _InterconnectInlineNotice(
                  icon: lock ? FushiIcons.lock : FushiIcons.lockOpen,
                  message: t.sync_pair_nfc_lock_hint,
                  tone: lock ? FushiCardTone.error : FushiCardTone.neutral,
                ),
              ],
            ),
            footer: Wrap(
              alignment: WrapAlignment.end,
              spacing: tokens.spacing.gap,
              children: <Widget>[
                adaptiveDialogAction(
                  context: ctx,
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(t.dialog_cancel),
                ),
                adaptiveDialogAction(
                  context: ctx,
                  isDefaultAction: true,
                  onPressed: () => Navigator.pop(ctx, lock),
                  child: Text(t.dialog_ok),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// 把 [link]（必须不带票据）写进 NFC 贴纸（Android），可选写后锁定。
Future<void> writeInterconnectPairNfcTag(
  BuildContext context,
  FushiPairLink link,
) async {
  assert(!link.hasTicket, 'NFC 贴纸是长期物，绝不写一次性票据');
  final bool? lock = await _promptInterconnectNfcLock(context);
  if (lock == null || !context.mounted) return;
  final String uri = link.withoutTicket().toUri();
  _showSnackBar(context, t.sync_pair_nfc_write_hint);
  InterconnectNfcWriteOutcome outcome;
  try {
    outcome = parseInterconnectNfcWriteOutcome(
      await _interconnectNfcChannel.invokeMethod<Object?>(
        'writeUri',
        <String, Object?>{'uri': uri, 'lock': lock},
      ),
    );
  } on PlatformException catch (e, st) {
    ErrorLogService.instance.log('InterconnectNfc.write', e, st);
    outcome = InterconnectNfcWriteOutcome.failed;
  }
  if (!context.mounted) return;
  _showSnackBar(
    context,
    interconnectNfcWriteMessage(outcome, lockRequested: lock),
  );
}
