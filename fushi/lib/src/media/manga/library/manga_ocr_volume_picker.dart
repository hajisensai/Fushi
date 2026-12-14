/// 「选择要识别的卷」：合集右键菜单与合集页的「识别文字」共用的勾选面板（拍板
/// xermqKZnVP）。列出一组漫画卷各自的识别状态，默认勾上全部还没识别的卷——直接
/// 确认就是「一键识别整套」，取消几项勾选就是「只识别指定的卷」。
///
/// 状态与目标都来自 [mangaOcrTargetsForBook]（书卡「识别文字」、作品页、ctl 路由
/// 的同一个判据），排队走 [enqueueMangaOcrTargets]，本文件不另写识别逻辑。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/library/manga_book_ocr.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_disclosure.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_core/fushi_core.dart';

/// 一卷漫画在勾选面板里的识别状态。
@immutable
class MangaOcrVolumeStatus {
  const MangaOcrVolumeStatus({
    required this.bookKey,
    required this.title,
    required this.pending,
    required this.recognizableCount,
  });

  final String bookKey;
  final String title;

  /// 还没识别的目标（本地卷至多一个；在线作品是已下载且未识别的章）。
  final List<MangaOcrTarget> pending;

  /// 能识别的单元总数（含已识别的）：本地卷 0 或 1，在线作品 = 已下载且读得出的
  /// 章数。0 = 这一卷没有可识别的内容（没下载 / `manga.json` 读不出）。
  final int recognizableCount;

  bool get hasPending => pending.isNotEmpty;
}

/// [bookKeys]（保持给定顺序、去重）里每一卷**漫画**的识别状态；不在库里的、不是
/// 漫画格式的直接略过。
Future<List<MangaOcrVolumeStatus>> loadMangaOcrVolumeStatuses(
  FushiDatabase database,
  Iterable<String> bookKeys,
) async {
  final List<MangaOcrVolumeStatus> volumes = <MangaOcrVolumeStatus>[];
  for (final String bookKey in <String>{...bookKeys}) {
    final EpubBookRow? row = await database.getEpubBook(bookKey);
    if (row == null || row.format != BookFormat.manga.dbValue) continue;
    final List<MangaOcrTarget> recognizable = await mangaOcrTargetsForBook(
      row,
      force: true,
    );
    volumes.add(
      MangaOcrVolumeStatus(
        bookKey: bookKey,
        title: row.title,
        pending: await pendingMangaOcrTargets(row),
        recognizableCount: recognizable.length,
      ),
    );
  }
  return volumes;
}

/// 弹勾选面板并把勾中的卷排进识别队列。返回排上的任务数（取消 / 没有可排的 → 0）。
///
/// [enginesOverride] / [lensGate] 只是测试缝，生产传 null。
Future<int> showMangaOcrVolumePicker({
  required BuildContext context,
  required AppModel appModel,
  required MangaOcrJobRegistry registry,
  required Iterable<String> bookKeys,
  MangaOcrWizardEngines? enginesOverride,
  GoogleLensDisclosureGate? lensGate,
}) async {
  final List<String> keys = bookKeys.toList(growable: false);
  final int? queued = await showAppDialog<int>(
    context: context,
    builder: (_) => MangaOcrVolumePickerDialog(
      appModel: appModel,
      registry: registry,
      bookKeys: keys,
      enginesOverride: enginesOverride,
      lensGate: lensGate,
    ),
  );
  return queued ?? 0;
}

/// 勾选面板本体。设计系统外观全部来自公共组件（[FushiAlertDialog] /
/// [FushiCheckboxListTile] / [FushiFilledButton]，M3E 与 Cupertino 由它们分派）。
class MangaOcrVolumePickerDialog extends StatefulWidget {
  const MangaOcrVolumePickerDialog({
    required this.appModel,
    required this.registry,
    required this.bookKeys,
    this.enginesOverride,
    this.lensGate,
    super.key,
  });

  final AppModel appModel;
  final MangaOcrJobRegistry registry;
  final List<String> bookKeys;
  final MangaOcrWizardEngines? enginesOverride;
  final GoogleLensDisclosureGate? lensGate;

  @override
  State<MangaOcrVolumePickerDialog> createState() =>
      _MangaOcrVolumePickerDialogState();
}

class _MangaOcrVolumePickerDialogState
    extends State<MangaOcrVolumePickerDialog> {
  List<MangaOcrVolumeStatus>? _volumes;
  final Set<String> _selected = <String>{};
  bool _starting = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final List<MangaOcrVolumeStatus> volumes = await loadMangaOcrVolumeStatuses(
      widget.appModel.database,
      widget.bookKeys,
    );
    if (!mounted) return;
    setState(() {
      _volumes = volumes;
      _selected
        ..clear()
        ..addAll(_pendingKeys(volumes));
    });
  }

  static Iterable<String> _pendingKeys(List<MangaOcrVolumeStatus> volumes) =>
      <String>[
        for (final MangaOcrVolumeStatus volume in volumes)
          if (volume.hasPending) volume.bookKey,
      ];

  String _statusLabel(MangaOcrVolumeStatus volume) {
    if (volume.recognizableCount == 0) {
      return t.manga_ocr_picker_status_unavailable;
    }
    if (!volume.hasPending) return t.manga_ocr_picker_status_done;
    // 本地卷只有「整卷未识别」一态；在线作品按章数报还差几章。
    if (volume.recognizableCount == 1) return t.manga_ocr_picker_status_pending;
    return t.manga_ocr_picker_status_partial(count: volume.pending.length);
  }

  Future<void> _start() async {
    final List<MangaOcrVolumeStatus>? volumes = _volumes;
    if (volumes == null || _starting) return;
    final List<MangaOcrTarget> targets = <MangaOcrTarget>[
      for (final MangaOcrVolumeStatus volume in volumes)
        if (_selected.contains(volume.bookKey)) ...volume.pending,
    ];
    if (targets.isEmpty) return;
    setState(() => _starting = true);
    final int queued = await enqueueMangaOcrTargets(
      context: context,
      appModel: widget.appModel,
      registry: widget.registry,
      targets: targets,
      enginesOverride: widget.enginesOverride,
      lensGate: widget.lensGate,
    );
    if (!mounted) return;
    if (queued == 0) {
      // 没有可用引擎 / 用户没同意上传：留在面板里，可以改完设置再试。
      setState(() => _starting = false);
      return;
    }
    FushiToast.show(msg: t.manga_series_ocr_queued);
    Navigator.of(context).pop(queued);
  }

  @override
  Widget build(BuildContext context) {
    final List<MangaOcrVolumeStatus>? volumes = _volumes;
    final List<String> pendingKeys = volumes == null
        ? const <String>[]
        : _pendingKeys(volumes).toList(growable: false);
    final Widget body;
    if (volumes == null) {
      body = const SizedBox(height: 96, child: FushiLoadingView());
    } else if (volumes.isEmpty) {
      body = Text(t.manga_ocr_picker_empty);
    } else if (pendingKeys.isEmpty) {
      body = Text(t.manga_library_ocr_none);
    } else {
      body = _buildList(volumes, pendingKeys);
    }
    return FushiAlertDialog(
      title: Text(t.manga_library_ocr_action),
      content: SizedBox(width: 520, child: body),
      actions: <Widget>[
        FushiTextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(t.dialog_cancel),
        ),
        if (pendingKeys.isNotEmpty)
          FushiFilledButton(
            key: const ValueKey<String>('manga_ocr_picker_start'),
            onPressed: _selected.isEmpty || _starting ? null : _start,
            child: Text(t.manga_ocr_picker_start(count: _selected.length)),
          ),
      ],
    );
  }

  Widget _buildList(
    List<MangaOcrVolumeStatus> volumes,
    List<String> pendingKeys,
  ) {
    final bool all = _selected.length == pendingKeys.length;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FushiCheckboxListTile(
          key: const ValueKey<String>('manga_ocr_picker_all'),
          tristate: true,
          value: all ? true : (_selected.isEmpty ? false : null),
          enabled: !_starting,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(t.batch_select_all),
          onChanged: (_) => setState(() {
            if (all) {
              _selected.clear();
            } else {
              _selected.addAll(pendingKeys);
            }
          }),
        ),
        Flexible(
          child: FushiEntranceScope(
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: volumes.length,
              itemBuilder: fushiStaggeredItemBuilder((
                BuildContext context,
                int index,
              ) {
                final MangaOcrVolumeStatus volume = volumes[index];
                return FushiCheckboxListTile(
                  key: ValueKey<String>(
                    'manga_ocr_picker_volume_${volume.bookKey}',
                  ),
                  value: _selected.contains(volume.bookKey),
                  // 已识别 / 没有可识别内容的卷只展示状态，勾不上。
                  enabled: volume.hasPending && !_starting,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(
                    volume.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(_statusLabel(volume)),
                  onChanged: (bool? checked) => setState(() {
                    if (checked ?? false) {
                      _selected.add(volume.bookKey);
                    } else {
                      _selected.remove(volume.bookKey);
                    }
                  }),
                );
              }),
            ),
          ),
        ),
      ],
    );
  }
}
