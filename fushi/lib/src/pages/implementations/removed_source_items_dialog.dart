/// 来源页「已移除的条目」：用户从库里移除、文件还留在这个来源里的书 / 漫画 / 有声书 / 视频 /
/// 游戏（反馈 XuYRmdvJOi）。扫描跳过它们；在这里恢复之后，下次扫描重新入库。
///
/// 全部由公共组件拼成（对话框 / 文字按钮随外观分 Fushi / Apple / 墨水屏），错峰进场，恢复一条
/// 时对话框高度平滑收回。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/source_library/source_dismissals.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

/// 列出来源 [sourceId] 里移除过的条目；返回用户是否恢复了至少一条（调用方据此重扫）。
Future<bool> showRemovedSourceItemsDialog({
  required BuildContext context,
  required FushiDatabase database,
  required int sourceId,
}) async {
  final List<RemovedSourceItem> items = await removedSourceItems(
    database,
    sourceId,
  );
  if (!context.mounted) return false;
  bool restored = false;
  await showAppDialog<void>(
    context: context,
    builder: (BuildContext _) => _RemovedSourceItemsDialog(
      items: items,
      restore: (Iterable<RemovedSourceItem> picked) async {
        await database.restoreDismissedSourceEntries(sourceId, <String>[
          for (final RemovedSourceItem item in picked) ...item.relPaths,
        ]);
        restored = true;
      },
    ),
  );
  return restored;
}

class _RemovedSourceItemsDialog extends StatefulWidget {
  const _RemovedSourceItemsDialog({required this.items, required this.restore});

  final List<RemovedSourceItem> items;
  final Future<void> Function(Iterable<RemovedSourceItem> items) restore;

  @override
  State<_RemovedSourceItemsDialog> createState() =>
      _RemovedSourceItemsDialogState();
}

class _RemovedSourceItemsDialogState extends State<_RemovedSourceItemsDialog> {
  late final List<RemovedSourceItem> _items = <RemovedSourceItem>[
    ...widget.items,
  ];
  bool _busy = false;

  Future<void> _restore(List<RemovedSourceItem> picked) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.restore(picked);
      if (mounted) setState(() => _items.removeWhere(picked.contains));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => FushiAlertDialog(
    key: const ValueKey<String>('media-source-removed-dialog'),
    icon: const FushiIcon(FushiIcons.history),
    title: Text(t.media_source_removed_title),
    scrollable: false,
    content: SizedBox(
      width: 480,
      child: FushiAnimatedSize(
        duration: fushiMotionDuration(context, FushiMotion.short),
        curve: FushiMotion.standard,
        alignment: Alignment.topCenter,
        child: _items.isEmpty
            ? SizedBox(
                width: double.infinity,
                child: Text(t.media_source_removed_empty),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(t.media_source_removed_description),
                  const SizedBox(height: 12),
                  Flexible(
                    child: FushiEntranceScope(
                      child: ListView.builder(
                        shrinkWrap: true,
                        padding: EdgeInsets.zero,
                        itemCount: _items.length,
                        itemBuilder: fushiStaggeredItemBuilder(
                          (BuildContext context, int index) =>
                              _row(context, _items[index]),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
      ),
    ),
    actions: <Widget>[
      if (_items.length > 1)
        adaptiveDialogAction(
          context: context,
          onPressed: _busy
              ? null
              : () => _restore(List<RemovedSourceItem>.of(_items)),
          child: Text(t.media_source_removed_restore_all),
        ),
      adaptiveDialogAction(
        context: context,
        onPressed: () => Navigator.pop(context),
        child: Text(t.dialog_close),
      ),
    ],
  );

  Widget _row(BuildContext context, RemovedSourceItem item) {
    final ThemeData theme = Theme.of(context);
    final TextStyle? detail = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final String when = t.media_source_removed_at(
      time: FushiTimeFormat.dateHourMinute(
        DateTime.fromMillisecondsSinceEpoch(item.removedAt),
      ),
    );
    return Padding(
      key: ValueKey<String>('media-source-removed-${item.uid}'),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyLarge,
                ),
                Text(
                  item.relPaths.length == 1
                      ? item.relPaths.single
                      : '${item.relPaths.first}  +${item.relPaths.length - 1}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: detail,
                ),
                Text(when, style: detail),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FushiTextButton(
            key: ValueKey<String>('media-source-removed-restore-${item.uid}'),
            onPressed: _busy ? null : () => _restore(<RemovedSourceItem>[item]),
            child: Text(t.media_source_removed_restore),
          ),
        ],
      ),
    );
  }
}
