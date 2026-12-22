/// 作品级内容语言的界面入口（反馈 b-dEyxLcFh）：合集菜单里的「内容语言」与库页多选
/// 的批量设置，视频库 / 书架 / 漫画库共用。
///
/// 选择器是书、视频、词典共用的 [showContentLanguagePicker]（两套设计系统都由它承载），
/// 这里只负责读当前值与写库。继承规则见 fushi_core 的 [WorkContentLanguages]。
library;

import 'package:flutter/widgets.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/content_language_picker.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_core/fushi_core.dart';

/// 单条选择器「自动」项下面那行：选「自动」会从所在合集继承到什么；没有是空串。
String inheritedContentLanguageLabel(String? inherited) => inherited == null
    ? ''
    : t.book_language_inherited(language: contentLanguageLabelOf(inherited));

/// 合集菜单里的「内容语言」：设 / 清整部作品的默认语言。成员自己设过的值不动。
///
/// 菜单行由库页自己摆（`DialogListAction` 在条目菜单页里，这里引它会把本文件接进
/// 界面的大 import 环）。
Future<void> pickCollectionContentLanguage({
  required BuildContext context,
  required FushiDatabase db,
  required int collectionId,
  VoidCallback? onChanged,
}) async {
  // 菜单拿的是库页那份快照，当前值以库里为准。
  final MediaCollectionRow? row = await db.getMediaCollectionById(collectionId);
  if (!context.mounted) return;
  await showContentLanguagePicker(
    context: context,
    title: t.book_language_action,
    description: t.collection_content_language_description,
    current: row?.contentLanguage,
    autoDetected: '',
    onSelected: (String? tag) async {
      await db.updateMediaCollectionContentLanguage(collectionId, tag);
      onChanged?.call();
    },
  );
}

/// 批量里的一张散卡：读 / 写它自己的内容语言列。
typedef BatchContentLanguageItem = ({
  Future<String?> Function() read,
  Future<void> Function(String? tag) write,
});

/// 多选后批量设内容语言：散卡写条目自己的语言，合集写作品级默认语言。所选当前值一致时
/// 选择器勾着它，不一致时勾「自动」。
Future<void> showBatchContentLanguagePicker({
  required BuildContext context,
  required FushiDatabase db,
  required Iterable<int> collectionIds,
  required List<BatchContentLanguageItem> items,
  required VoidCallback onDone,
}) async {
  final List<int> collections = collectionIds.toList();
  final Set<String?> current = <String?>{
    for (final BatchContentLanguageItem item in items) await item.read(),
    for (final int id in collections)
      (await db.getMediaCollectionById(id))?.contentLanguage,
  };
  if (!context.mounted || current.isEmpty) return;
  await showContentLanguagePicker(
    context: context,
    title: t.book_language_action,
    description: t.book_language_batch_description,
    current: current.length == 1 ? current.single : null,
    autoDetected: '',
    onSelected: (String? tag) async {
      await db.transaction(() async {
        for (final BatchContentLanguageItem item in items) {
          await item.write(tag);
        }
        for (final int id in collections) {
          await db.updateMediaCollectionContentLanguage(id, tag);
        }
      });
      onDone();
      FushiToast.show(
        msg: t.book_language_batch_done(n: items.length + collections.length),
        severity: ToastSeverity.success,
      );
    },
  );
}
