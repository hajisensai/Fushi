import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/lookup/gal_attached_text_controller.dart';
import 'package:fushi/src/lookup/gal_hook_text_overlay_controller.dart';
import 'package:fushi/src/lookup/gal_lookup_calibration_draft.dart';
import 'package:fushi/src/lookup/gal_lookup_calibration_projection.dart';
import 'package:fushi/src/lookup/gal_lookup_surface_profile.dart';
import 'package:fushi/src/pages/implementations/gal_lookup_samples_dialog.dart';
import 'package:fushi/src/pages/implementations/gal_workbench_chrome.dart';
import 'package:fushi/src/platform/gal_hook_text_overlay_channel.dart';
import 'package:fushi/src/utils/adaptive/fushi_apple_surface.dart';
import 'package:fushi/src/utils/components/apple/apple_text_style.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_tag.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// Compact, always-present controls for the Windows no-OCR lookup surface.
///
/// The page passes its one shared [GalAttachedTextController]; this widget does
/// not subscribe to the gal session independently.
class GalAttachedLookupWorkbench extends StatelessWidget {
  const GalAttachedLookupWorkbench({
    required this.controller,
    required this.hasSelectedBodyThread,
    required this.bodyPreview,
    super.key,
  });

  final GalAttachedTextController controller;
  final bool hasSelectedBodyThread;
  final String bodyPreview;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (BuildContext context, Widget? child) {
        final GalLookupSurfaceProfileV1? profile = controller.profile;
        final GalLookupSurfaceMode mode =
            profile?.mode ?? GalLookupSurfaceMode.auto;
        final bool riskModeActive = controller.isUnsafeInputActive;
        final GalAttachedUnsafeRiskAcceptanceRequest? riskRequest =
            controller.unsafeRiskAcceptanceRequest;
        final bool riskPending = controller.needsUnsafeRiskAcceptance;
        // 自动模式也保留校准入口。模式决定运行时如何使用结果，不能阻断
        // 用户为当前游戏准备或修正校准样本。
        final bool calibrationExposed =
            mode == GalLookupSurfaceMode.auto ||
            mode == GalLookupSurfaceMode.attachedOnly;
        final bool canOpenCalibration =
            hasSelectedBodyThread && controller.canCalibrate;
        final bool showThreadRequiredPill =
            mode == GalLookupSurfaceMode.attachedOnly && !hasSelectedBodyThread;

        final String profileValue = profile == null || profile.variants.isEmpty
            ? t.game_lookup_attached_profile_missing
            : '${t.game_lookup_attached_profile_ready} '
                  '(${profile.variants.length})';
        final String detailsMessage = <String>[
          '${t.game_lookup_attached_native_status}: '
              '${controller.nativeStatus ?? '—'}',
          '${t.game_lookup_attached_provider}: '
              '${galAttachedProviderLabel(providerKind: controller.providerKind, providerId: controller.providerId, providerStatus: controller.providerStatus, fallbackStatus: controller.status, unknownLabel: t.game_lookup_attached_provider_unknown)}',
          '${t.game_lookup_attached_shield}: '
              '${_shieldLabel(controller.shieldStatus.conclusion)}',
          '${t.game_lookup_attached_risk}: '
              '${riskModeActive
                  ? t.game_lookup_attached_risk_active
                  : riskPending
                  ? t.game_lookup_attached_risk_pending
                  : t.game_lookup_attached_risk_safe}',
        ].join('\n');

        // 2026-11 拼贴改版：「游戏内查词」从一行混杂的灰标签改成一组能力小卡——
        // 分区标题（+ 技术细节信息钮 / 风险确认）下面是等宽小卡：查词模式（点开
        // 模式菜单）、启用状态（语义色状态签）、校准档案（可校准时点卡直接校准）、
        // 对话校准。每格都是「小标签 + 当前值」，状态一眼可读、样式统一。
        return FushiSkinSwitch(
          apple: (BuildContext context) => _buildApple(
            context,
            profile: profile,
            mode: mode,
            riskRequest: riskRequest,
            calibrationExposed: calibrationExposed,
            canOpenCalibration: canOpenCalibration,
            showThreadRequiredPill: showThreadRequiredPill,
            profileValue: profileValue,
            detailsMessage: detailsMessage,
          ),
          material: (BuildContext context) => Material(
            key: const ValueKey<String>('game-attached-lookup-workbench'),
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                GalWorkbenchSectionHeader(
                  icon: FushiIcons.touch,
                  title: t.game_lookup_attached_title,
                  trailing: <Widget>[
                    if (riskRequest != null)
                      FushiTextButton.icon(
                        key: const ValueKey<String>(
                          'game-attached-lookup-accept-risk',
                        ),
                        onPressed: () => _acceptRisk(context, riskRequest),
                        icon: const FushiIcon(FushiIcons.warning, size: 18),
                        label: Text(t.game_lookup_attached_risk_accept),
                      ),
                    FushiTooltip(
                      message:
                          '${t.game_lookup_attached_no_ocr}\n$detailsMessage',
                      child: const Padding(
                        key: ValueKey<String>('game-attached-lookup-details'),
                        padding: EdgeInsets.all(8),
                        child: FushiIcon(FushiIcons.info, size: 18),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                GalWorkbenchTileGrid(
                  minTileWidth: 140,
                  children: <Widget>[
                    FushiPopupMenuButton<String>(
                      key: const ValueKey<String>('game-attached-lookup-mode'),
                      tooltip: t.game_lookup_attached_mode,
                      onSelected: (String action) {
                        if (action.startsWith('mode:')) {
                          final GalLookupSurfaceMode selected =
                              GalLookupSurfaceMode.values.firstWhere(
                                (GalLookupSurfaceMode value) =>
                                    value.wireName == action.substring(5),
                              );
                          unawaited(controller.setMode(selected));
                        } else if (action == 'calibrate') {
                          unawaited(_openCalibration(context));
                        } else if (action == 'clear') {
                          unawaited(_clearProfile(context));
                        }
                      },
                      itemBuilder: (BuildContext context) =>
                          <PopupMenuEntry<String>>[
                            PopupMenuItem<String>(
                              enabled: false,
                              child: Text(t.game_lookup_attached_no_ocr),
                            ),
                            for (final GalLookupSurfaceMode value
                                in GalLookupSurfaceMode.values)
                              CheckedPopupMenuItem<String>(
                                value: 'mode:${value.wireName}',
                                checked: value == mode,
                                enabled: controller.target != null,
                                child: Text(_modeLabel(value)),
                              ),
                            if (calibrationExposed)
                              PopupMenuItem<String>(
                                key: const ValueKey<String>(
                                  'game-attached-lookup-calibrate',
                                ),
                                value: 'calibrate',
                                enabled: canOpenCalibration,
                                child: Text(t.game_lookup_attached_calibrate),
                              ),
                            if (profile != null)
                              PopupMenuItem<String>(
                                key: const ValueKey<String>(
                                  'game-attached-lookup-clear-profile',
                                ),
                                value: 'clear',
                                child: Text(
                                  t.game_lookup_attached_profile_clear,
                                ),
                              ),
                          ],
                      child: GalWorkbenchCapabilityFace(
                        icon: FushiIcons.filter,
                        label: t.game_lookup_attached_mode,
                        value: Text(_modeLabel(mode)),
                        trailingIcon: FushiIcons.expandMore,
                      ),
                    ),
                    // 状态枚举一律本地化（此前 `status.name` 原样上屏，界面上出现
                    // 「状态: disabled」），并按语义着色：可用 = 成功、待处理 = 警告、
                    // 过渡态 = 强调、其余中性。
                    GalWorkbenchCapabilityFace(
                      icon: galAttachedTextStatusIcon(controller.status),
                      label: t.game_lookup_attached_status,
                      value: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: GalWorkbenchStatusChip(
                          key: const ValueKey<String>(
                            'game-attached-lookup-status',
                          ),
                          icon: galAttachedTextStatusIcon(controller.status),
                          label: galAttachedTextStatusLabel(controller.status),
                          tone: galAttachedTextStatusTone(controller.status),
                          tooltip: t.game_lookup_attached_status,
                        ),
                      ),
                    ),
                    // 校准档案：能校准时整卡就是校准入口（与模式菜单里的「校准」同一
                    // 动作），不能校准时只读。
                    GalWorkbenchCapabilityTile(
                      focusId: const FushiFocusId(
                        'game-attached-lookup-profile-tile',
                      ),
                      onTap: calibrationExposed && canOpenCalibration
                          ? () => unawaited(_openCalibration(context))
                          : null,
                      tooltip: calibrationExposed && canOpenCalibration
                          ? t.game_lookup_attached_calibrate
                          : null,
                      face: GalWorkbenchCapabilityFace(
                        icon: Icons.straighten_outlined,
                        label: t.game_lookup_attached_profile,
                        value: Text(profileValue),
                        filled: false,
                        warning: showThreadRequiredPill,
                        trailingIcon: calibrationExposed && canOpenCalibration
                            ? FushiIcons.chevronRight
                            : null,
                      ),
                    ),
                    if (calibrationExposed)
                      GalWorkbenchCapabilityTile(
                        key: const ValueKey<String>(
                          'game-attached-lookup-dialogue-samples',
                        ),
                        focusId: const FushiFocusId(
                          'game-attached-lookup-dialogue-samples',
                        ),
                        onTap:
                            hasSelectedBodyThread &&
                                controller.executableSha256 != null &&
                                controller.currentClient != null
                            ? () => unawaited(
                                _openSamples(
                                  context,
                                  slot: GalLookupCalibrationSlotV1.dialogue,
                                ),
                              )
                            : null,
                        face: GalWorkbenchCapabilityFace(
                          icon: FushiIcons.quote,
                          label: t.game_lookup_samples_dialogue,
                          value: Text(t.game_lookup_attached_calibrate),
                          filled: false,
                          enabled:
                              hasSelectedBodyThread &&
                              controller.executableSha256 != null &&
                              controller.currentClient != null,
                          trailingIcon: FushiIcons.chevronRight,
                        ),
                      ),
                  ],
                ),
                if (showThreadRequiredPill)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                    child: FushiTagChip(
                      label:
                          '${t.game_lookup_attached_calibrate}: '
                          '${t.game_lookup_attached_thread_required}',
                      status: FushiStatusTone.warning,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Cupertino 外观：同一组数据与动作摆成 inset grouped 行——查词模式是 Apple
  /// 下拉（各模式行首 ✓、校准 / 清除档案），状态是系统色文字，校准档案与对话校准
  /// 是可点的去往行。不经 Material（无 PopupMenuItem / Material 透明层）。
  Widget _buildApple(
    BuildContext context, {
    required GalLookupSurfaceProfileV1? profile,
    required GalLookupSurfaceMode mode,
    required GalAttachedUnsafeRiskAcceptanceRequest? riskRequest,
    required bool calibrationExposed,
    required bool canOpenCalibration,
    required bool showThreadRequiredPill,
    required String profileValue,
    required String detailsMessage,
  }) {
    final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
    final FushiAppleColors apple = appleColorsOf(context);
    final bool samplesEnabled =
        hasSelectedBodyThread &&
        controller.executableSha256 != null &&
        controller.currentClient != null;
    final bool calibrateEnabled = calibrationExposed && canOpenCalibration;
    final TextStyle valueStyle = metrics
        .subtitleStyle(context)
        .copyWith(color: apple.secondaryLabel);
    final int count = calibrationExposed ? 4 : 3;
    Widget row({
      required int index,
      required IconData icon,
      required String label,
      required Widget value,
      VoidCallback? onTap,
      FushiFocusId? focusId,
      Key? key,
      bool chevron = false,
    }) => FushiGroupedListItem(
      key: key,
      index: index,
      count: count,
      onTap: onTap,
      focusId: focusId,
      child: FushiListItem(
        density: FushiListDensity.compact,
        leading: FushiIcon(
          icon,
          size: metrics.leadingIconSize,
          color: apple.accent,
        ),
        title: Text(label),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 140),
              child: DefaultTextStyle.merge(
                style: valueStyle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                child: value,
              ),
            ),
            if (chevron) ...<Widget>[
              const SizedBox(width: 4),
              const FushiAppleChevron(),
            ],
          ],
        ),
      ),
    );
    final Color statusColor = switch (galAttachedTextStatusTone(
      controller.status,
    )) {
      FushiTagTone.success => apple.success,
      FushiTagTone.warning => apple.warning,
      FushiTagTone.error => apple.destructive,
      FushiTagTone.accent => apple.accent,
      _ => apple.secondaryLabel,
    };
    return Column(
      key: const ValueKey<String>('game-attached-lookup-workbench'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: <Widget>[
            if (riskRequest != null)
              FushiTextButton.icon(
                key: const ValueKey<String>('game-attached-lookup-accept-risk'),
                onPressed: () => _acceptRisk(context, riskRequest),
                icon: const FushiIcon(FushiIcons.warning, size: 18),
                label: Text(t.game_lookup_attached_risk_accept),
              ),
            FushiTooltip(
              message: '${t.game_lookup_attached_no_ocr}\n$detailsMessage',
              child: Padding(
                key: const ValueKey<String>('game-attached-lookup-details'),
                padding: const EdgeInsets.all(6),
                child: FushiIcon(
                  FushiIcons.info,
                  size: metrics.leadingIconSize,
                  color: apple.secondaryLabel,
                ),
              ),
            ),
          ],
        ),
        FushiMenuAnchor(
          menuChildren: <Widget>[
            for (final GalLookupSurfaceMode value
                in GalLookupSurfaceMode.values)
              RadioMenuButton<GalLookupSurfaceMode>(
                value: value,
                groupValue: mode,
                onChanged: controller.target == null
                    ? null
                    : (GalLookupSurfaceMode? picked) {
                        if (picked != null) {
                          unawaited(controller.setMode(picked));
                        }
                      },
                child: Text(_modeLabel(value)),
              ),
            if (calibrationExposed)
              MenuItemButton(
                key: const ValueKey<String>('game-attached-lookup-calibrate'),
                onPressed: canOpenCalibration
                    ? () => unawaited(_openCalibration(context))
                    : null,
                child: Text(t.game_lookup_attached_calibrate),
              ),
            if (profile != null)
              MenuItemButton(
                key: const ValueKey<String>(
                  'game-attached-lookup-clear-profile',
                ),
                onPressed: () => unawaited(_clearProfile(context)),
                child: Text(t.game_lookup_attached_profile_clear),
              ),
          ],
          builder: (BuildContext context, MenuController menu, Widget? child) =>
              row(
                key: const ValueKey<String>('game-attached-lookup-mode'),
                index: 0,
                icon: FushiIcons.filter,
                label: t.game_lookup_attached_mode,
                value: Text(_modeLabel(mode)),
                focusId: const FushiFocusId('game-attached-lookup-mode'),
                onTap: () => menu.isOpen ? menu.close() : menu.open(),
                chevron: true,
              ),
        ),
        row(
          index: 1,
          icon: galAttachedTextStatusIcon(controller.status),
          label: t.game_lookup_attached_status,
          value: Text(
            galAttachedTextStatusLabel(controller.status),
            key: const ValueKey<String>('game-attached-lookup-status'),
            style: valueStyle.copyWith(color: statusColor),
          ),
        ),
        row(
          index: 2,
          icon: Icons.straighten_outlined,
          label: t.game_lookup_attached_profile,
          value: Text(profileValue),
          focusId: const FushiFocusId('game-attached-lookup-profile-tile'),
          onTap: calibrateEnabled
              ? () => unawaited(_openCalibration(context))
              : null,
          chevron: calibrateEnabled,
        ),
        if (calibrationExposed)
          row(
            key: const ValueKey<String>(
              'game-attached-lookup-dialogue-samples',
            ),
            index: 3,
            icon: FushiIcons.quote,
            label: t.game_lookup_samples_dialogue,
            value: Text(t.game_lookup_attached_calibrate),
            focusId: const FushiFocusId(
              'game-attached-lookup-dialogue-samples',
            ),
            onTap: samplesEnabled
                ? () => unawaited(
                    _openSamples(
                      context,
                      slot: GalLookupCalibrationSlotV1.dialogue,
                    ),
                  )
                : null,
            chevron: true,
          ),
        if (showThreadRequiredPill)
          Padding(
            padding: EdgeInsets.fromLTRB(metrics.rowHorizontal, 6, 8, 0),
            child: Text(
              '${t.game_lookup_attached_calibrate}: '
              '${t.game_lookup_attached_thread_required}',
              style: metrics
                  .footnoteStyle(context)
                  .copyWith(color: apple.warning),
            ),
          ),
      ],
    );
  }

  Future<bool> _confirmRisk(BuildContext context) async {
    final bool? accepted = await showAppDialog<bool>(
      context: context,
      builder: (BuildContext context) => FushiAlertDialog(
        title: Row(
          children: <Widget>[
            const FushiIcon(Icons.warning_amber_rounded),
            const SizedBox(width: 8),
            Expanded(child: Text(t.game_lookup_attached_risk_title)),
          ],
        ),
        content: Text(t.game_lookup_attached_risk_body),
        actions: <Widget>[
          FushiTextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(t.dialog_cancel),
          ),
          FushiFilledButton(
            key: const ValueKey<String>('game-attached-lookup-risk-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(t.game_lookup_attached_risk_accept),
          ),
        ],
      ),
    );
    return accepted == true;
  }

  Future<void> _acceptRisk(
    BuildContext context,
    GalAttachedUnsafeRiskAcceptanceRequest request,
  ) async {
    if (!await _confirmRisk(context) || !context.mounted) return;
    await controller.acceptUnsafeRiskAndRetry(request);
  }

  Future<void> _openSamples(
    BuildContext context, {
    required GalLookupCalibrationSlotV1 slot,
  }) async {
    final String? hash = controller.executableSha256;
    final GalLookupReferenceClientV1? client = controller.currentClient;
    final GalAttachedSurfaceTarget? target = controller.target;
    if (hash == null || client == null || target == null) return;
    final BuildContext hostContext = context;
    GalLookupCalibrationSlotV1 activeSlot = slot;
    GalLookupCalibrationDraft? draft;
    while (true) {
      if (!context.mounted ||
          controller.executableSha256 != hash ||
          controller.target?.matches(target) != true) {
        return;
      }
      final GalLookupSurfaceVariantV1? seed = controller.profile
          ?.nearestVariantForClient(client, slot: activeSlot);
      GalLookupCalibrationSlotV1? requestedSlot;
      // M3E 全屏对话框；Apple 下 macOS 档窗口 sheet、iOS 档整页（返回 = 关闭，
      // 走同一条 _finish 保存出口）。
      draft = await showAdaptiveDialogSurface<GalLookupCalibrationDraft>(
        context: hostContext,
        barrierDismissible: false,
        builder: (BuildContext dialogContext) => GalLookupSamplesDialog(
          exeSha256: hash,
          initialRect:
              seed?.bodyRect ?? GalAttachedTextController.defaultBodyRect,
          initialLayout: seed?.layout ?? const GalLookupTextLayoutV1(),
          slot: activeSlot,
          onOpenNarrationCalibration:
              activeSlot == GalLookupCalibrationSlotV1.dialogue
              ? () async {
                  requestedSlot = GalLookupCalibrationSlotV1.narration;
                  Navigator.of(dialogContext).pop();
                }
              : null,
          onOpenDialogueCalibration:
              activeSlot == GalLookupCalibrationSlotV1.narration
              ? () async {
                  requestedSlot = GalLookupCalibrationSlotV1.dialogue;
                  Navigator.of(dialogContext).pop();
                }
              : null,
          nativeGeometryActive:
              controller.status == GalAttachedTextStatus.activeNative,
          capture:
              GalHookTextOverlayController.instance.captureCalibrationSample,
        ),
      );
      if (!context.mounted ||
          controller.executableSha256 != hash ||
          controller.target?.matches(target) != true) {
        return;
      }
      if (draft != null) break;
      if (requestedSlot == null) return;
      final GalLookupCalibrationSlotV1? nextSlot = requestedSlot;
      if (nextSlot == null) return;
      activeSlot = nextSlot;
    }
    if (draft.layout.cellGrid == null) {
      await _openCalibration(context, draft: draft, slot: activeSlot);
      return;
    }
    final GalLookupSurfaceProfileV1? profile = controller.profile;
    if (!(profile?.unsafeLeftClickAccepted ?? false) &&
        !await _confirmRisk(context)) {
      return;
    }
    if (!context.mounted ||
        controller.executableSha256 != hash ||
        controller.target?.matches(target) != true) {
      return;
    }
    final GalLookupReferenceClientV1? measuredClient =
        draft.layoutReferenceClient;
    if (!draft.validFor(hash) ||
        draft.samples.isEmpty ||
        measuredClient == null) {
      _showFailure(context, t.game_lookup_attached_calibration_failed);
      return;
    }
    final GalLookupSurfaceVariantV1? variant = projectGalCalibrationToSource(
      client: measuredClient,
      rect: draft.rect,
      layout: draft.layout,
      slot: activeSlot,
      metadata:
          draft.layoutCaptureMetadata ??
          draft.samples.first.capture.captureMetadata,
    );
    if (variant == null) {
      _showFailure(context, t.game_lookup_attached_calibration_failed);
      return;
    }
    final bool applied = await controller.applyMeasuredCalibration(
      expectedTarget: target,
      expectedExeSha256: hash,
      variant: variant,
    );
    if (!applied && context.mounted) {
      _showFailure(context, t.game_lookup_attached_calibration_failed);
    }
  }

  Future<void> _openCalibration(
    BuildContext context, {
    GalLookupCalibrationDraft? draft,
    GalLookupCalibrationSlotV1? slot,
  }) async {
    if (!hasSelectedBodyThread || !controller.canCalibrate) return;
    final GalLookupSurfaceProfileV1? profile = controller.profile;
    final bool alreadyAccepted = profile?.unsafeLeftClickAccepted ?? false;
    if (!alreadyAccepted && !await _confirmRisk(context)) return;
    if (!context.mounted) return;

    final String previewText = controller.latestSourceText.isNotEmpty
        ? controller.latestSourceText
        : bodyPreview;
    final GalAttachedProbePlan? probePlan = buildGalAttachedProbePlan(
      previewText,
    );
    if (probePlan == null) {
      _showFailure(context, t.game_lookup_attached_calibration_short_text);
      return;
    }
    final GalLookupSurfaceVariantV1? initial =
        draft?.layoutReferenceClient == null
        ? null
        : projectGalCalibrationToSource(
            client: draft!.layoutReferenceClient!,
            rect: draft.rect,
            layout: draft.layout,
            metadata:
                draft.layoutCaptureMetadata ??
                (draft.samples.isEmpty
                    ? null
                    : draft.samples.first.capture.captureMetadata),
          );
    if (draft != null && initial == null) {
      _showFailure(context, t.game_lookup_attached_calibration_failed);
      return;
    }
    final bool started = await controller.beginCalibration(
      acceptUnsafeLeftClick: true,
      slot: slot ?? draft?.slot,
      initialBodyRect: initial?.bodyRect,
      initialLayout: initial?.layout,
    );
    if (!context.mounted) {
      if (started) await controller.cancelCalibration();
      return;
    }
    if (!started || controller.draftBodyRect == null) {
      _showFailure(context, t.game_lookup_attached_calibration_failed);
      return;
    }

    bool? committed;
    try {
      // Apple 下 macOS 档 sheet（不能点外部关）/ iOS 档整页（返回 = 取消，返回
      // null，与「取消」同走下面的 cancelCalibration）。
      committed = await showAdaptiveDialogSurface<bool>(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext context) => GalAttachedCalibrationDialog(
          controller: controller,
          previewText: previewText,
          probePlan: probePlan,
          initialRect:
              controller.draftBodyRect ??
              GalAttachedTextController.defaultBodyRect,
          initialLayout:
              controller.draftLayout ?? const GalLookupTextLayoutV1(),
        ),
      );
    } finally {
      if (committed != true && controller.calibrationActive) {
        await controller.cancelCalibration();
      }
    }
  }

  Future<void> _clearProfile(BuildContext context) async {
    final bool? clear = await showAppDialog<bool>(
      context: context,
      builder: (BuildContext context) => FushiAlertDialog(
        title: Text(t.game_lookup_attached_profile_clear_title),
        content: Text(t.game_lookup_attached_profile_clear_body),
        actions: <Widget>[
          FushiTextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(t.dialog_cancel),
          ),
          FushiFilledButton(
            key: const ValueKey<String>('game-attached-lookup-clear-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(t.dialog_clear),
          ),
        ],
      ),
    );
    if (clear == true) await controller.clearProfile();
  }

  void _showFailure(BuildContext context, String message) {
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(FushiSnackBar(content: Text(message)));
  }

  String _modeLabel(GalLookupSurfaceMode mode) => switch (mode) {
    GalLookupSurfaceMode.auto => t.game_lookup_attached_mode_auto,
    GalLookupSurfaceMode.nativeOnly => t.game_lookup_attached_mode_native_only,
    GalLookupSurfaceMode.attachedOnly =>
      t.game_lookup_attached_mode_attached_only,
    GalLookupSurfaceMode.off => t.game_lookup_attached_mode_off,
  };

  String _shieldLabel(GalAttachedShieldConclusion conclusion) =>
      switch (conclusion) {
        GalAttachedShieldConclusion.verified =>
          t.game_lookup_attached_shield_verified,
        GalAttachedShieldConclusion.partial =>
          t.game_lookup_attached_shield_partial,
        GalAttachedShieldConclusion.knownUncovered =>
          t.game_lookup_attached_shield_known_uncovered,
        GalAttachedShieldConclusion.faulted =>
          t.game_lookup_attached_shield_faulted,
        GalAttachedShieldConclusion.unknown =>
          t.game_lookup_attached_shield_unknown,
      };
}

/// [GalAttachedTextStatus] 的用户可读标签（替代 `status.name` 直接上屏）。
String galAttachedTextStatusLabel(GalAttachedTextStatus status) =>
    switch (status) {
      GalAttachedTextStatus.disabled => t.game_lookup_attached_status_disabled,
      GalAttachedTextStatus.resolvingTarget =>
        t.game_lookup_attached_status_resolving_target,
      GalAttachedTextStatus.waitingForBodyThread =>
        t.game_lookup_attached_status_waiting_body_thread,
      GalAttachedTextStatus.needsRiskAcceptance =>
        t.game_lookup_attached_status_needs_risk_acceptance,
      GalAttachedTextStatus.needsCalibration =>
        t.game_lookup_attached_status_needs_calibration,
      GalAttachedTextStatus.calibrating =>
        t.game_lookup_attached_status_calibrating,
      GalAttachedTextStatus.activeNative =>
        t.game_lookup_attached_status_active_native,
      GalAttachedTextStatus.activeAttached =>
        t.game_lookup_attached_status_active_attached,
      GalAttachedTextStatus.suspended =>
        t.game_lookup_attached_status_suspended,
      GalAttachedTextStatus.fallback => t.game_lookup_attached_status_fallback,
    };

/// [GalAttachedTextStatus] 的语义色调：可用 = 成功、需要用户处理 = 警告、
/// 过渡态 = 强调、关闭 / 暂停 = 中性。
FushiTagTone galAttachedTextStatusTone(GalAttachedTextStatus status) =>
    switch (status) {
      GalAttachedTextStatus.activeNative ||
      GalAttachedTextStatus.activeAttached => FushiTagTone.success,
      GalAttachedTextStatus.waitingForBodyThread ||
      GalAttachedTextStatus.needsRiskAcceptance ||
      GalAttachedTextStatus.needsCalibration ||
      GalAttachedTextStatus.fallback => FushiTagTone.warning,
      GalAttachedTextStatus.resolvingTarget ||
      GalAttachedTextStatus.calibrating => FushiTagTone.accent,
      GalAttachedTextStatus.disabled ||
      GalAttachedTextStatus.suspended => FushiTagTone.neutral,
    };

/// [GalAttachedTextStatus] 的状态图标（形状与色调双通道，墨水屏 / 色觉障碍下
/// 只看形状也分得清）。
IconData galAttachedTextStatusIcon(GalAttachedTextStatus status) =>
    switch (status) {
      GalAttachedTextStatus.activeNative ||
      GalAttachedTextStatus.activeAttached => Icons.check_circle_outline,
      GalAttachedTextStatus.waitingForBodyThread ||
      GalAttachedTextStatus.needsRiskAcceptance ||
      GalAttachedTextStatus.needsCalibration ||
      GalAttachedTextStatus.fallback => Icons.error_outline,
      GalAttachedTextStatus.resolvingTarget ||
      GalAttachedTextStatus.calibrating => Icons.autorenew,
      GalAttachedTextStatus.disabled => Icons.do_not_disturb_on_outlined,
      GalAttachedTextStatus.suspended => Icons.pause_circle_outline,
    };

/// Stable technical provider label. Unknown future ids retain their numbers so
/// field reports stay actionable without pretending they are recognized.
String galAttachedProviderLabel({
  required int? providerKind,
  required int? providerId,
  required int? providerStatus,
  required GalAttachedTextStatus fallbackStatus,
  required String unknownLabel,
}) {
  const Map<int, String> ids = <int, String>{
    1: 'KiriKiri TJS',
    2: "Ren'Py",
    3: 'Siglus',
    4: 'Leaf/AQUAPLUS',
    5: 'SGRE',
    6: 'Tyrano DOM',
    7: 'Unity TMP',
    8: 'Unity UGUI',
    9: 'GDI positioned',
    10: 'DirectWrite positioned',
    11: 'attached_calibrated',
    12: 'pixel_template_experimental',
    13: 'typewriter_diff_experimental',
  };
  const Map<int, String> kinds = <int, String>{
    1: 'runtime_layout',
    2: 'engine_exact_layout',
    3: 'positioned_text_api',
    4: 'attached_calibrated',
    5: 'pixel_template_experimental',
    6: 'typewriter_diff_experimental',
  };
  const Map<int, String> statuses = <int, String>{
    0: 'unavailable',
    1: 'ready',
    2: 'active',
    3: 'suspended',
    4: 'faulted',
  };
  String? provider = providerId == null
      ? null
      : ids[providerId] ?? 'provider#$providerId';
  provider ??= providerKind == null
      ? null
      : kinds[providerKind] ?? 'kind#$providerKind';
  provider ??= switch (fallbackStatus) {
    GalAttachedTextStatus.activeAttached ||
    GalAttachedTextStatus.calibrating => 'attached_calibrated',
    GalAttachedTextStatus.activeNative => 'native',
    _ => null,
  };
  if (provider == null) return unknownLabel;
  if (providerStatus == null) return provider;
  return '$provider · ${statuses[providerStatus] ?? 'status#$providerStatus'}';
}

class GalAttachedProbePlan {
  const GalAttachedProbePlan({
    required this.startIndex,
    required this.middleIndex,
    required this.endIndex,
    required this.startText,
    required this.middleText,
    required this.endText,
  });

  final int startIndex;
  final int middleIndex;
  final int endIndex;
  final String startText;
  final String middleText;
  final String endText;
}

/// Chooses three distinct Unicode-scalar starts while preserving UTF-16 wire
/// indices. It never selects the low half of a surrogate pair.
GalAttachedProbePlan? buildGalAttachedProbePlan(String text) {
  final List<int> starts = <int>[];
  for (int offset = 0; offset < text.length;) {
    starts.add(offset);
    final int first = text.codeUnitAt(offset);
    final bool surrogatePair =
        first >= 0xD800 &&
        first <= 0xDBFF &&
        offset + 1 < text.length &&
        text.codeUnitAt(offset + 1) >= 0xDC00 &&
        text.codeUnitAt(offset + 1) <= 0xDFFF;
    offset += surrogatePair ? 2 : 1;
  }
  if (starts.length < 3) return null;
  final int start = starts.first;
  final int middle = starts[starts.length ~/ 2];
  final int end = starts.last;
  String scalarAt(int index) {
    final int next = starts.firstWhere(
      (int value) => value > index,
      orElse: () => text.length,
    );
    return text.substring(index, next);
  }

  return GalAttachedProbePlan(
    startIndex: start,
    middleIndex: middle,
    endIndex: end,
    startText: scalarAt(start),
    middleText: scalarAt(middle),
    endText: scalarAt(end),
  );
}

class GalAttachedCalibrationDialog extends StatefulWidget {
  const GalAttachedCalibrationDialog({
    required this.controller,
    required this.previewText,
    required this.probePlan,
    required this.initialRect,
    required this.initialLayout,
    super.key,
  });

  final GalAttachedTextController controller;
  final String previewText;
  final GalAttachedProbePlan probePlan;
  final GalLookupNormalizedRectV1 initialRect;
  final GalLookupTextLayoutV1 initialLayout;

  @override
  State<GalAttachedCalibrationDialog> createState() =>
      _GalAttachedCalibrationDialogState();
}

class _GalAttachedCalibrationDialogState
    extends State<GalAttachedCalibrationDialog>
    with StateResourceScope<GalAttachedCalibrationDialog> {
  late GalLookupNormalizedRectV1 _rect;
  late GalLookupTextLayoutV1 _layout;
  late final TextEditingController _fontController;
  late final int _previewTextGeneration;
  bool _startConfirmed = false;
  bool _middleConfirmed = false;
  bool _endConfirmed = false;
  bool _committing = false;
  String? _error;
  Future<void> _draftQueue = Future<void>.value();

  @override
  void initState() {
    super.initState();
    _rect = widget.initialRect;
    _layout = widget.initialLayout;
    _fontController = TextEditingController(text: _layout.fontFamily);
    _previewTextGeneration = widget.controller.textGeneration;
    widget.controller.addListener(_adoptNativeDraft);
    onTeardown(() => widget.controller.removeListener(_adoptNativeDraft));
  }

  @override
  void dispose() {
    _fontController.dispose();
    super.dispose();
  }

  void _adoptNativeDraft() {
    if (!mounted) return;
    final GalLookupNormalizedRectV1 nextRect =
        widget.controller.draftBodyRect ?? _rect;
    final GalLookupTextLayoutV1 nextLayout =
        widget.controller.draftLayout ?? _layout;
    setState(() {
      _rect = nextRect;
      _layout = nextLayout;
      if (_fontController.text != nextLayout.fontFamily) {
        _fontController.value = TextEditingValue(
          text: nextLayout.fontFamily,
          selection: TextSelection.collapsed(
            offset: nextLayout.fontFamily.length,
          ),
        );
      }
    });
  }

  GalAttachedCalibrationProbes get _probes => GalAttachedCalibrationProbes(
    startIndex: widget.probePlan.startIndex,
    middleIndex: widget.probePlan.middleIndex,
    endIndex: widget.probePlan.endIndex,
    startConfirmed: _startConfirmed && _startObserved,
    middleConfirmed: _middleConfirmed && _middleObserved,
    endConfirmed: _endConfirmed && _endObserved,
  );

  bool get _previewCurrent =>
      widget.controller.latestSourceText == widget.previewText &&
      widget.controller.textGeneration == _previewTextGeneration;

  bool get _startObserved =>
      _previewCurrent &&
      widget.controller.probeStartObservedIndex == widget.probePlan.startIndex;
  bool get _middleObserved =>
      _previewCurrent &&
      widget.controller.probeMiddleObservedIndex ==
          widget.probePlan.middleIndex;
  bool get _endObserved =>
      _previewCurrent &&
      widget.controller.probeEndObservedIndex == widget.probePlan.endIndex;

  bool get _allConfirmed =>
      widget.controller.calibrationActive &&
      widget.controller.calibrationStatus !=
          GalAttachedCalibrationStatus.failed &&
      _startConfirmed &&
      _middleConfirmed &&
      _endConfirmed &&
      _startObserved &&
      _middleObserved &&
      _endObserved;

  void _queueDraftPush() {
    final GalLookupNormalizedRectV1 rect = _rect;
    final GalLookupTextLayoutV1 layout = _layout;
    final GalAttachedCalibrationProbes probes = _probes;
    _draftQueue = _draftQueue.then((_) async {
      if (!mounted || !_previewCurrent) return;
      final bool styleOk = await widget.controller.updateCalibrationStyle(
        layout,
      );
      if (!mounted || !_previewCurrent) return;
      final bool rectOk = await widget.controller.updateCalibration(
        bodyRect: rect,
        probes: probes,
      );
      if (mounted && (!styleOk || !rectOk)) {
        setState(() => _error = t.game_lookup_attached_calibration_failed);
      }
    });
  }

  void _setRect(GalLookupNormalizedRectV1 value) {
    if (!value.isValid) return;
    setState(() {
      _rect = value;
      _error = null;
    });
  }

  void _setLayout(GalLookupTextLayoutV1 value) {
    if (!value.isValid) return;
    setState(() {
      _layout = value;
      _error = null;
    });
  }

  GalLookupTextLayoutV1 _copyLayout({
    String? fontFamily,
    double? fontSizePerClientHeight,
    double? letterSpacing,
    double? lineHeight,
    String? textAlign,
    String? verticalAlign,
  }) => GalLookupTextLayoutV1(
    fontFamily: fontFamily ?? _layout.fontFamily,
    fontSizePerClientHeight:
        fontSizePerClientHeight ?? _layout.fontSizePerClientHeight,
    letterSpacingPerClientHeight:
        letterSpacing ?? _layout.letterSpacingPerClientHeight,
    lineHeight: lineHeight ?? _layout.lineHeight,
    textAlign: textAlign ?? _layout.textAlign,
    verticalAlign: verticalAlign ?? _layout.verticalAlign,
    paddingPerClientHeight: _layout.paddingPerClientHeight,
    cellGrid: _layout.cellGrid,
    quotedTextOnly: _layout.quotedTextOnly,
    punctuationVisualBounds: _layout.punctuationVisualBounds,
    characterAdvances: _layout.characterAdvances,
  );

  void _setStartConfirmed(bool? value) {
    setState(() => _startConfirmed = value == true);
    _queueDraftPush();
  }

  void _setMiddleConfirmed(bool? value) {
    setState(() => _middleConfirmed = value == true);
    _queueDraftPush();
  }

  void _setEndConfirmed(bool? value) {
    setState(() => _endConfirmed = value == true);
    _queueDraftPush();
  }

  Future<void> _commit() async {
    if (!_allConfirmed || _committing) return;
    setState(() {
      _committing = true;
      _error = null;
    });
    _queueDraftPush();
    await _draftQueue;
    if (!mounted) return;
    if (!_allConfirmed) {
      setState(() => _committing = false);
      return;
    }
    final bool committed = await widget.controller.commitCalibration(
      probes: _probes,
    );
    if (!mounted) return;
    if (committed) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _committing = false;
      _error = t.game_lookup_attached_calibration_failed;
    });
  }

  /// 状态卡：校准状态是这张对话框的「现在在哪一步」。M3E 铺饱和色块（失败 /
  /// 文本已变 = error，其余 secondary），色块随状态切换；Apple 是系统提示横幅。
  Widget _statusCard() {
    final bool statusFailed =
        !_previewCurrent ||
        widget.controller.calibrationStatus ==
            GalAttachedCalibrationStatus.failed;
    Widget statusText(TextStyle? style) => Semantics(
      liveRegion: true,
      child: Text(
        _calibrationStatusText(),
        key: const ValueKey<String>('game-attached-calibration-status'),
        style: style,
      ),
    );
    return FushiSkinSwitch(
      material: (BuildContext context) {
        final FushiCardTone tone = statusFailed
            ? FushiCardTone.error
            : FushiCardTone.secondary;
        // 状态卡前景：主题字阶自带 onSurface，色块上要显式换成 on 色。
        final Color? foreground = fushiCardToneColors(
          context,
          tone,
        )?.onContainer;
        return FushiCard(
          tone: tone,
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Row(
            children: <Widget>[
              FushiIcon(
                statusFailed ? FushiIcons.warning : FushiIcons.settings,
                size: 20,
                color: foreground,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: statusText(
                  context.fushiType.bodyMediumEmphasized.copyWith(
                    color: foreground,
                  ),
                ),
              ),
            ],
          ),
        );
      },
      apple: (BuildContext context) => FushiInlineNotice(
        severity: statusFailed
            ? FushiNoticeSeverity.error
            : FushiNoticeSeverity.info,
        icon: statusFailed ? FushiIcons.warning : FushiIcons.settings,
        message: statusText(null),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final _CalibrationTypeStyle type = _CalibrationTypeStyle.of(context);
    final Widget body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _statusCard(),
        const SizedBox(height: 16),
        Text(t.game_lookup_attached_preview, style: type.section),
        const SizedBox(height: 6),
        FushiCard(
          padding: EdgeInsets.all(tokens.spacing.rowVertical),
          child: SelectableText(widget.previewText),
        ),
        const SizedBox(height: 16),
        if (_layout.cellGrid != null) ...[
          Text(t.game_lookup_samples_auto_grid),
          Text(t.game_lookup_samples_auto_success),
        ] else ...[
          Text(t.game_lookup_attached_body_rect, style: type.subsection),
          Text(t.game_lookup_attached_calibration_region_help),
          _RatioSlider(
            label: t.game_lookup_attached_left,
            value: _rect.left,
            min: 0,
            max: 1 - _rect.width,
            onChanged: (double value) => _setRect(
              GalLookupNormalizedRectV1(
                left: value,
                top: _rect.top,
                width: _rect.width,
                height: _rect.height,
              ),
            ),
            onChangeEnd: (_) => _queueDraftPush(),
          ),
          _RatioSlider(
            label: t.game_lookup_attached_top,
            value: _rect.top,
            min: 0,
            max: 1 - _rect.height,
            onChanged: (double value) => _setRect(
              GalLookupNormalizedRectV1(
                left: _rect.left,
                top: value,
                width: _rect.width,
                height: _rect.height,
              ),
            ),
            onChangeEnd: (_) => _queueDraftPush(),
          ),
          _RatioSlider(
            label: t.game_lookup_attached_width,
            value: _rect.width,
            min: 0.02,
            max: 1 - _rect.left,
            onChanged: (double value) => _setRect(
              GalLookupNormalizedRectV1(
                left: _rect.left,
                top: _rect.top,
                width: value,
                height: _rect.height,
              ),
            ),
            onChangeEnd: (_) => _queueDraftPush(),
          ),
          _RatioSlider(
            label: t.game_lookup_attached_height,
            value: _rect.height,
            min: 0.02,
            max: 1 - _rect.top,
            onChanged: (double value) => _setRect(
              GalLookupNormalizedRectV1(
                left: _rect.left,
                top: _rect.top,
                width: _rect.width,
                height: value,
              ),
            ),
            onChangeEnd: (_) => _queueDraftPush(),
          ),
          const SizedBox(height: 8),
          FushiTextFormFieldControl(
            key: const ValueKey<String>(
              'game-attached-calibration-font-family',
            ),
            controller: _fontController,
            decoration: InputDecoration(
              labelText: t.game_lookup_attached_font_family,
              border: const OutlineInputBorder(),
            ),
            onFieldSubmitted: (String value) {
              _setLayout(_copyLayout(fontFamily: value.trim()));
              _queueDraftPush();
            },
          ),
          const SizedBox(height: 8),
          _RatioSlider(
            label: t.game_lookup_attached_font_size,
            value: _layout.fontSizePerClientHeight,
            min: 0.01,
            max: 0.12,
            fractionDigits: 3,
            onChanged: (double value) =>
                _setLayout(_copyLayout(fontSizePerClientHeight: value)),
            onChangeEnd: (_) => _queueDraftPush(),
          ),
          _RatioSlider(
            label: t.game_lookup_attached_letter_spacing,
            value: _layout.letterSpacingPerClientHeight.clamp(-0.02, 0.05),
            min: -0.02,
            max: 0.05,
            fractionDigits: 3,
            onChanged: (double value) =>
                _setLayout(_copyLayout(letterSpacing: value)),
            onChangeEnd: (_) => _queueDraftPush(),
          ),
          _RatioSlider(
            label: t.game_lookup_attached_line_height,
            value: _layout.lineHeight.clamp(0.5, 2.5),
            min: 0.5,
            max: 2.5,
            fractionDigits: 2,
            onChanged: (double value) =>
                _setLayout(_copyLayout(lineHeight: value)),
            onChangeEnd: (_) => _queueDraftPush(),
          ),
          const SizedBox(height: 10),
          // 对齐方式是三选一的小枚举：M3E 连接式按钮组（Apple 分段控件）
          // 一眼看全，比下拉少一次点开。值域与旧下拉一致（left / center /
          // right、top / center / bottom）。
          Wrap(
            spacing: 16,
            runSpacing: 12,
            children: <Widget>[
              _AlignSegments(
                key: const ValueKey<String>(
                  'game-attached-calibration-text-align',
                ),
                label: t.game_lookup_attached_text_align,
                value: _layout.textAlign,
                options: <(String, String)>[
                  ('left', t.game_lookup_attached_align_left),
                  ('center', t.game_lookup_attached_align_center),
                  ('right', t.game_lookup_attached_align_right),
                ],
                onChanged: (String value) {
                  _setLayout(_copyLayout(textAlign: value));
                  _queueDraftPush();
                },
              ),
              _AlignSegments(
                key: const ValueKey<String>(
                  'game-attached-calibration-vertical-align',
                ),
                label: t.game_lookup_attached_vertical_align,
                value: _layout.verticalAlign,
                options: <(String, String)>[
                  ('top', t.game_lookup_attached_align_top),
                  ('center', t.game_lookup_attached_align_center),
                  ('bottom', t.game_lookup_attached_align_bottom),
                ],
                onChanged: (String value) {
                  _setLayout(_copyLayout(verticalAlign: value));
                  _queueDraftPush();
                },
              ),
            ],
          ),
          const SizedBox(height: 16),
        ],
        if (_previewCurrent &&
            widget.controller.calibrationStatus ==
                GalAttachedCalibrationStatus.ready) ...<Widget>[
          Text(t.game_lookup_attached_probes_hint),
          const SizedBox(height: 8),
        ],
        FushiGroupedListItem(
          index: 0,
          count: 3,
          selected: _startConfirmed && _startObserved,
          child: FushiListItem(
            key: const ValueKey<String>(
              'game-attached-calibration-probe-start',
            ),
            density: FushiListDensity.compact,
            padding: EdgeInsets.symmetric(
              horizontal: tokens.spacing.gap,
              vertical: tokens.spacing.gap / 2,
            ),
            leading: FushiCheckbox(
              value: _startConfirmed,
              onChanged: _startObserved ? _setStartConfirmed : null,
            ),
            onTap: _startObserved
                ? () => _setStartConfirmed(!_startConfirmed)
                : null,
            title: Text(
              '${t.game_lookup_attached_probe_start}: '
              '${widget.probePlan.startText}'
              '${_startObserved ? '' : ' · ${t.game_lookup_attached_probe_waiting}'}',
            ),
          ),
        ),
        FushiGroupedListItem(
          index: 1,
          count: 3,
          selected: _middleConfirmed && _middleObserved,
          child: FushiListItem(
            key: const ValueKey<String>(
              'game-attached-calibration-probe-middle',
            ),
            density: FushiListDensity.compact,
            padding: EdgeInsets.symmetric(
              horizontal: tokens.spacing.gap,
              vertical: tokens.spacing.gap / 2,
            ),
            leading: FushiCheckbox(
              value: _middleConfirmed,
              onChanged: _middleObserved ? _setMiddleConfirmed : null,
            ),
            onTap: _middleObserved
                ? () => _setMiddleConfirmed(!_middleConfirmed)
                : null,
            title: Text(
              '${t.game_lookup_attached_probe_middle}: '
              '${widget.probePlan.middleText}'
              '${_middleObserved ? '' : ' · ${t.game_lookup_attached_probe_waiting}'}',
            ),
          ),
        ),
        FushiGroupedListItem(
          index: 2,
          count: 3,
          selected: _endConfirmed && _endObserved,
          child: FushiListItem(
            key: const ValueKey<String>('game-attached-calibration-probe-end'),
            density: FushiListDensity.compact,
            padding: EdgeInsets.symmetric(
              horizontal: tokens.spacing.gap,
              vertical: tokens.spacing.gap / 2,
            ),
            leading: FushiCheckbox(
              value: _endConfirmed,
              onChanged: _endObserved ? _setEndConfirmed : null,
            ),
            onTap: _endObserved ? () => _setEndConfirmed(!_endConfirmed) : null,
            title: Text(
              '${t.game_lookup_attached_probe_end}: '
              '${widget.probePlan.endText}'
              '${_endObserved ? '' : ' · ${t.game_lookup_attached_probe_waiting}'}',
            ),
          ),
        ),
        if (_error != null)
          Text(
            _error!,
            style: TextStyle(
              color: fushiStatusColor(context, FushiStatusTone.error),
            ),
          ),
      ],
    );
    final List<Widget> actions = <Widget>[
      FushiTextButton(
        key: const ValueKey<String>('game-attached-calibration-cancel'),
        onPressed: _committing ? null : () => Navigator.of(context).pop(false),
        child: Text(t.dialog_cancel),
      ),
      FushiFilledButton(
        key: const ValueKey<String>('game-attached-calibration-commit'),
        onPressed: _allConfirmed && !_committing ? _commit : null,
        child: _committing
            ? const SizedBox.square(
                dimension: 18,
                child: FushiCircularProgressIndicator(strokeWidth: 2),
              )
            : Text(t.game_lookup_attached_calibration_commit),
      ),
    ];
    // Apple：macOS 档窗口 sheet / iOS 档整页（showAdaptiveDialogSurface 推出来）；
    // M3E 仍是对话框。内容体与状态只有这一份，外壳由组件按呈现给。
    return FushiDialogSurfaceFrame(
      title: t.game_lookup_attached_calibration_title,
      dialogWidth: 620,
      actions: actions,
      body: body,
    );
  }

  String _calibrationStatusText() {
    if (!_previewCurrent) {
      return t.game_lookup_attached_calibration_text_changed;
    }
    return switch (widget.controller.calibrationStatus) {
      GalAttachedCalibrationStatus.idle =>
        t.game_lookup_attached_calibration_ended,
      GalAttachedCalibrationStatus.preparing =>
        t.game_lookup_attached_calibration_preparing,
      GalAttachedCalibrationStatus.ready =>
        t.game_lookup_attached_calibration_ready,
      GalAttachedCalibrationStatus.paused =>
        t.game_lookup_attached_calibration_paused,
      GalAttachedCalibrationStatus.failed =>
        t.game_lookup_attached_calibration_unavailable,
    };
  }
}

class _RatioSlider extends StatelessWidget {
  const _RatioSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    required this.onChangeEnd,
    this.fractionDigits = 2,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;
  final int fractionDigits;

  @override
  Widget build(BuildContext context) {
    final double safeMax = max <= min ? min + 0.001 : max;
    final double safeValue = value.clamp(min, safeMax);
    return Row(
      children: <Widget>[
        SizedBox(width: 150, child: Text(label)),
        Expanded(
          child: FushiSlider(
            value: safeValue,
            min: min,
            max: safeMax,
            onChanged: onChanged,
            onChangeEnd: onChangeEnd,
          ),
        ),
        SizedBox(
          width: 52,
          child: Text(
            safeValue.toStringAsFixed(fractionDigits),
            textAlign: TextAlign.end,
            // 等宽数字：拖动时数值不左右抖。
            style: _CalibrationTypeStyle.of(context).value.tabular,
          ),
        ),
      ],
    );
  }
}

/// 校准对话框里的三选一对齐方式：标题 + M3E 连接式按钮组（Apple 分段控件）。
///
/// 允许空选（旧数据可能写了三项以外的值，按钮组不该因此断言），点已选项不会
/// 清空——空集合直接忽略。
class _AlignSegments extends StatelessWidget {
  const _AlignSegments({
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
    super.key,
  });

  final String label;
  final String value;
  final List<(String, String)> options;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(label, style: _CalibrationTypeStyle.of(context).label),
        const SizedBox(height: 6),
        FushiSegmentedButton<String>(
          showSelectedIcon: false,
          emptySelectionAllowed: true,
          segments: <ButtonSegment<String>>[
            for (final (String v, String text) in options)
              ButtonSegment<String>(value: v, label: Text(text)),
          ],
          selected: <String>{
            for (final (String v, String _) in options)
              if (v == value) v,
          },
          onSelectionChanged: (Set<String> next) {
            if (next.isEmpty || next.first == value) return;
            onChanged(next.first);
          },
        ),
      ],
    );
  }
}

/// 校准对话框的字样（样式契约）：数值读数、选项标题与分节标题。M3E 取 labelLarge /
/// labelLargeEmphasized / titleSmallEmphasized；Apple 取副标题字号（标题
/// semibold），分节标题取标题字号 semibold。
@immutable
class _CalibrationTypeStyle implements FushiSkinStyle {
  const _CalibrationTypeStyle({
    required this.value,
    required this.label,
    required this.section,
    required this.subsection,
  });

  factory _CalibrationTypeStyle.of(BuildContext context) =>
      fushiStyleBySkin<_CalibrationTypeStyle>(
        context,
        material: () => _CalibrationTypeStyle(
          value: context.fushiType.labelLarge,
          label: context.fushiType.labelLargeEmphasized,
          section: context.fushiType.labelLargeEmphasized,
          subsection: context.fushiType.titleSmallEmphasized,
        ),
        apple: () {
          final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
          final TextStyle section = appleTextStyle(
            context,
            size: metrics.titleSize,
            weight: FontWeight.w600,
          );
          return _CalibrationTypeStyle(
            value: metrics.subtitleStyle(context),
            label: appleTextStyle(
              context,
              size: metrics.subtitleSize,
              weight: FontWeight.w600,
            ),
            section: section,
            subsection: section,
          );
        },
      );

  final TextStyle value;
  final TextStyle label;

  /// 「预览」这类分节标题。
  final TextStyle section;

  /// 「正文区域」这类小节标题（Apple 下与 [section] 同级）。
  final TextStyle subsection;
}
