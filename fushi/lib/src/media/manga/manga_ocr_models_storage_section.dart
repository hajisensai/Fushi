import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_local_model_labels.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_model_downloads.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_engine/ocr/manga_ocr_custom_model.dart';
import 'package:fushi_engine/ocr/manga_ocr_local_model.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart'
    show ModelAssetProgress;
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 「设置 › 存储 › 本机 OCR 模型」正文：**每个本机模型一行**，逐个下载 / 取消 /
/// 删除。
///
/// 漫画 OCR 设置里只管「用哪个」，那里的下载 / 删除只作用于当前选中的模型；换过
/// 模型的用户磁盘上会留着别的模型（经典 manga-ocr 一套约 470 MB），以前只能在存储总览里
/// 看见一个裸目录。这里把每个模型都摆出来。
///
/// 下载走全局 [MangaOcrModelDownloads]（与设置区同一份，离开页面照跑），删除走
/// [MangaOcrService.deleteModels] 原语——不裸删目录。服务按模型经 [serviceFor]
/// 注入，测试注 fake。
class MangaOcrModelsStorageSection extends ConsumerStatefulWidget {
  const MangaOcrModelsStorageSection({
    required this.serviceFor,
    this.models,
    this.customModelSlot,
    super.key,
  });

  /// The user-imported slot (what is imported decides whether its row offers
  /// anything); null = the real one.
  final MangaOcrCustomModelSlot? customModelSlot;

  /// 取某个模型的服务（真实现 `createMangaOcrService(localModel: model)`）。
  final MangaOcrService Function(MangaOcrLocalModel model) serviceFor;

  /// 要列出的模型；null = 本平台可用的全部模型。
  final List<MangaOcrLocalModel>? models;

  @override
  ConsumerState<MangaOcrModelsStorageSection> createState() =>
      _MangaOcrModelsStorageSectionState();
}

class _ModelRow {
  _ModelRow(this.model, this.service);

  final MangaOcrLocalModel model;
  final MangaOcrService service;
  MangaOcrModelStatus? status;

  /// Custom slot only: what is imported (null = nothing).
  MangaOcrCustomModelInfo? customInfo;
  bool loading = true;
  bool deleting = false;
  bool wasDownloading = false;
}

class _MangaOcrModelsStorageSectionState
    extends ConsumerState<MangaOcrModelsStorageSection>
    with StateResourceScope<MangaOcrModelsStorageSection> {
  late final MangaOcrModelDownloads _downloads;
  late final List<_ModelRow> _rows;

  @override
  void initState() {
    super.initState();
    _downloads = ref.read(mangaOcrModelDownloadsProvider);
    _rows = <_ModelRow>[
      for (final MangaOcrLocalModel model
          in widget.models ?? platformMangaOcrLocalModels())
        _ModelRow(model, widget.serviceFor(model))
          ..wasDownloading = _downloads.isActive(model),
    ];
    // 退场只摘监听：下载在后台继续。
    listenTo(_downloads, _onDownloadsChanged);
    for (final _ModelRow row in _rows) {
      unawaited(_loadStatus(row));
    }
  }

  void _onDownloadsChanged() {
    if (!mounted) return;
    setState(() {});
    for (final _ModelRow row in _rows) {
      final bool downloading = _downloads.isActive(row.model);
      if (row.wasDownloading && !downloading) unawaited(_loadStatus(row));
      row.wasDownloading = downloading;
    }
  }

  Future<void> _loadStatus(_ModelRow row) async {
    MangaOcrModelStatus? status;
    MangaOcrCustomModelInfo? customInfo;
    try {
      status = await row.service.modelStatus();
    } catch (_) {
      status = null;
    }
    if (row.model.isUserImported) {
      try {
        customInfo =
            await (widget.customModelSlot ?? MangaOcrCustomModelStore())
                .readInfo();
      } catch (_) {
        customInfo = null;
      }
    }
    if (!mounted) return;
    setState(() {
      row.status = status;
      row.customInfo = customInfo;
      row.loading = false;
    });
  }

  void _startDownload(_ModelRow row) {
    _downloads.start(row.model, row.service);
  }

  Future<void> _confirmDelete(_ModelRow row) async {
    final bool ok = await showFushiConfirmDialog(
      context: context,
      title: t.manga_ocr_delete_confirm_title,
      message:
          '${localModelLabel(row.model)}\n\n'
          '${t.manga_ocr_delete_confirm_message}',
      icon: FushiIcons.delete,
      confirmLabel: t.manga_ocr_delete,
      destructive: true,
    );
    if (!ok || !mounted) return;
    setState(() => row.deleting = true);
    int freed = 0;
    try {
      freed = await row.service.deleteModels();
    } finally {
      if (mounted) setState(() => row.deleting = false);
    }
    if (!mounted) return;
    FushiToast.show(
      msg: freed > 0
          ? t.manga_ocr_delete_done_freed(size: FushiByteFormat.bytes(freed))
          : t.manga_ocr_delete_done,
      severity: ToastSeverity.success,
    );
    await _loadStatus(row);
  }

  String _subtitle(_ModelRow row) {
    final MangaOcrModelStatus? status = row.status;
    final ModelAssetProgress? progress = _downloads.progressOf(row.model);
    final List<String> parts = <String>[];
    if (progress != null) {
      if (status != null && status.totalBytes > 0) {
        parts.add(
          t.manga_ocr_download_total_progress(
            done: FushiByteFormat.bytes(progress.receivedBytes),
            total: FushiByteFormat.bytes(status.totalBytes),
          ),
        );
      }
    } else if (status != null && _customSlotEmpty(row)) {
      // Nothing to download here: the model is added on the OCR settings card.
      parts.add(t.manga_ocr_custom_model_empty_title);
      if (status.hasAnyFiles) {
        parts.add(
          t.manga_ocr_model_disk_usage(
            size: FushiByteFormat.bytes(status.diskBytes),
          ),
        );
      }
    } else if (status != null) {
      parts.add(
        status.allReady
            ? t.manga_ocr_model_status_ready
            : t.manga_ocr_model_status_missing,
      );
      if (status.hasAnyFiles) {
        parts.add(
          t.manga_ocr_model_disk_usage(
            size: FushiByteFormat.bytes(status.diskBytes),
          ),
        );
      }
      if (!status.allReady && status.totalBytes > 0) {
        parts.add(
          t.manga_ocr_model_download_size(
            size: FushiByteFormat.bytes(status.totalBytes),
          ),
        );
      }
    }
    parts.add(localModelDescription(row.model));
    return parts.join(' · ');
  }

  Widget _actions(_ModelRow row) {
    final MangaOcrModelStatus? status = row.status;
    final ModelAssetProgress? progress = _downloads.progressOf(row.model);
    if (progress != null) {
      return FushiTextButton(
        key: ValueKey<String>('ocr-models-cancel-${row.model.key}'),
        onPressed: progress.cancelling
            ? null
            : () => unawaited(_downloads.cancel(row.model)),
        child: Text(t.dialog_cancel),
      );
    }
    if (row.loading || status == null) {
      return const SizedBox(
        width: 18,
        height: 18,
        child: FushiCircularProgressIndicator(strokeWidth: 2),
      );
    }
    final Widget delete = FushiOutlinedButton.icon(
      key: ValueKey<String>('ocr-models-delete-${row.model.key}'),
      onPressed: row.deleting ? null : () => unawaited(_confirmDelete(row)),
      icon: row.deleting
          ? const SizedBox(
              width: 16,
              height: 16,
              child: FushiCircularProgressIndicator(strokeWidth: 2),
            )
          : const FushiIcon(FushiIcons.delete, size: 18),
      label: Text(t.manga_ocr_delete),
    );
    if (status.allReady) return delete;
    if (_customSlotEmpty(row)) {
      return status.hasAnyFiles ? delete : const SizedBox.shrink();
    }
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        FushiFilledButton.icon(
          key: ValueKey<String>('ocr-models-download-${row.model.key}'),
          onPressed: row.deleting ? null : () => _startDownload(row),
          icon: const FushiIcon(FushiIcons.download, size: 18),
          label: Text(
            status.hasResumableDownload
                ? t.manga_ocr_download_resume
                : t.manga_ocr_download,
          ),
        ),
        // 不全但磁盘上有残留（中断的 `.part`、换档遗留）也得能清掉。
        if (status.hasAnyFiles) delete,
      ],
    );
  }

  /// The user-imported slot with nothing imported: its only downloadable files
  /// are the shared detectors, which cannot run on their own, so the row offers
  /// no download.
  static bool _customSlotEmpty(_ModelRow row) =>
      row.model.isUserImported && row.customInfo == null;

  Widget _row(_ModelRow row) {
    final ModelAssetProgress? progress = _downloads.progressOf(row.model);
    final int total = row.status?.totalBytes ?? 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AdaptiveSettingsRow(
          key: ValueKey<String>('ocr-models-row-${row.model.key}'),
          title: localModelLabel(row.model),
          subtitle: _subtitle(row),
          icon: (row.status?.allReady ?? false)
              ? FushiIcons.filled(FushiIcons.success)
              : FushiIcons.download,
          showIcon: true,
          controlBelow: true,
          trailing: Align(
            alignment: Alignment.centerLeft,
            child: _actions(row),
          ),
        ),
        if (progress != null) ...<Widget>[
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: FushiDesignTokens.of(context).spacing.rowHorizontal,
            ),
            child: FushiLinearProgressIndicator(
              value: total <= 0
                  ? null
                  : (progress.receivedBytes / total).clamp(0.0, 1.0),
            ),
          ),
          const SizedBox(height: 8),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    // 透明 Material：cupertino 桌面嵌入渲染下设置正文没有 Material 祖先。
    return Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: EdgeInsets.fromLTRB(
              FushiDesignTokens.of(context).spacing.rowHorizontal,
              8,
              FushiDesignTokens.of(context).spacing.rowHorizontal,
              4,
            ),
            child: Text(
              t.storage_ocr_models_hint,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          for (final _ModelRow row in _rows) _row(row),
        ],
      ),
    );
  }
}
