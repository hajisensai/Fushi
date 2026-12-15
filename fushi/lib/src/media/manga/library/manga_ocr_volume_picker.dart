/// 「选择要识别的卷」：合集右键菜单与合集页的「识别文字」共用的勾选面板（拍板
/// xermqKZnVP）。列出一组漫画卷各自的识别状态，默认勾上全部还没识别的卷——直接
/// 确认就是「一键识别整套」，取消几项勾选就是「只识别指定的卷」。
///
/// 状态与目标都来自 [loadMangaOcrStatusesForBooks]（书卡「识别文字」、多选、ctl
/// 路由的同一份判据：每份 `manga.json` 只读一次、在后台 isolate 上读），排队由调用方
/// 注入（入口 `recognizeMangaTextForBooks` / `showMangaOcrVolumePicker` 在
/// `manga_book_ocr.dart`，交 `enqueueMangaOcrTargets`），本文件不另写识别逻辑，也不碰
/// AppModel（面板被书架页 import，读 AppModel 会把它连进 lib/ 的大 import 环）。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/library/manga_ocr_status.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 勾选面板本体。设计系统外观全部来自公共组件（[FushiAlertDialog] /
/// [FushiCheckboxListTile] / [FushiFilledButton]，M3E 与 Cupertino 由它们分派）。
class MangaOcrVolumePickerDialog extends StatefulWidget {
  const MangaOcrVolumePickerDialog({
    required this.database,
    required this.bookKeys,
    required this.enqueue,
    super.key,
  });

  /// 读各卷识别状态用的库。
  final FushiDatabase database;
  final List<String> bookKeys;

  /// 把勾中的卷的目标排进识别队列，返回排上的任务数（0 = 没有可用引擎 / 用户没同意
  /// 上传，面板留着可以改完设置再试）。
  final Future<int> Function(BuildContext context, List<MangaOcrTarget> targets)
  enqueue;

  @override
  State<MangaOcrVolumePickerDialog> createState() =>
      _MangaOcrVolumePickerDialogState();
}

class _MangaOcrVolumePickerDialogState
    extends State<MangaOcrVolumePickerDialog> {
  List<MangaBookOcrStatus>? _volumes;
  final Set<String> _selected = <String>{};
  bool _starting = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final List<MangaBookOcrStatus> volumes = await loadMangaOcrStatusesForBooks(
      widget.database,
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

  static Iterable<String> _pendingKeys(List<MangaBookOcrStatus> volumes) =>
      <String>[
        for (final MangaBookOcrStatus volume in volumes)
          if (volume.hasPending) volume.bookKey,
      ];

  String _statusLabel(MangaBookOcrStatus volume) {
    if (volume.recognizableCount == 0) {
      return t.manga_ocr_picker_status_unavailable;
    }
    if (!volume.hasPending) return t.manga_ocr_picker_status_done;
    // 本地卷只有「整卷未识别」一态；在线作品按章数报还差几章。
    if (volume.recognizableCount == 1) return t.manga_ocr_picker_status_pending;
    return t.manga_ocr_picker_status_partial(count: volume.pending.length);
  }

  Future<void> _start() async {
    final List<MangaBookOcrStatus>? volumes = _volumes;
    if (volumes == null || _starting) return;
    final List<MangaOcrTarget> targets = <MangaOcrTarget>[
      for (final MangaBookOcrStatus volume in volumes)
        if (_selected.contains(volume.bookKey)) ...volume.pending,
    ];
    if (targets.isEmpty) return;
    setState(() => _starting = true);
    final int queued = await widget.enqueue(context, targets);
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
    final List<MangaBookOcrStatus>? volumes = _volumes;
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
    List<MangaBookOcrStatus> volumes,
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
                final MangaBookOcrStatus volume = volumes[index];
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
