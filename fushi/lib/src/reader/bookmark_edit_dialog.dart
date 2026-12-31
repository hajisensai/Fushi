/// 书签标题 / 备注的编辑框与配套动作，小说、漫画、PDF 三个阅读器的书签列表共用一份。
///
/// 与正文批注分开：批注是划选正文后写的（`reader_bookmark_logic.dart` 的
/// `isReaderAnnotation`，整段存在 `Bookmark.label`），不经这里编辑。
///
/// 对话框外壳与输入框走 `FushiAlertDialog` / `FushiTextFieldControl`，M3E 与 Apple 两套
/// 外观由它们各自给出。
library;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_audio/fushi_audio.dart' show Bookmark, BookmarkRepository;
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:material_ui/material_ui.dart';

/// 编辑框交回的内容。[customTitle] 为 null = 用自动标题；[note] 为 null = 没有备注。
typedef BookmarkTextEdit = ({String? customTitle, String? note});

/// 弹出书签编辑框；取消返回 null。
///
/// [autoTitle] 是这条书签不改名时显示的标题（章名 / 页码）：没改过名时标题框先填它，
/// 原样留着或清空都算「用自动标题」，不会把当时的章名冻结成自定义标题。
Future<BookmarkTextEdit?> showBookmarkEditDialog({
  required BuildContext context,
  required Bookmark bookmark,
  required String autoTitle,
}) => showAppDialog<BookmarkTextEdit>(
  context: context,
  builder: (_) => _BookmarkEditDialog(bookmark: bookmark, autoTitle: autoTitle),
);

/// 把 [edit] 写进 [bookmark]，返回改后的书签；书签已不在或写库失败时提示并返回 null。
Future<Bookmark?> saveBookmarkTextEdit(
  FushiDatabase database,
  Bookmark bookmark,
  BookmarkTextEdit edit,
) async {
  final int? id = bookmark.id;
  Bookmark? saved;
  if (id != null) {
    try {
      saved = await BookmarkRepository(
        database,
      ).editBookmarkText(id, customTitle: edit.customTitle, note: edit.note);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('Bookmark.editText', error, stack);
    }
  }
  if (saved == null) {
    FushiToast.show(
      msg: t.reader_bookmark_edit_failed,
      severity: ToastSeverity.error,
    );
  }
  return saved;
}

/// 删书签前的确认：带备注的书签先问一句（备注会一起删掉，删除不可撤销），没有备注的
/// 直接放行。
Future<bool> confirmBookmarkRemoval(
  BuildContext context,
  Bookmark bookmark,
) async {
  if (bookmark.note == null) return true;
  return showFushiConfirmDialog(
    context: context,
    title: t.reader_bookmark_delete,
    message: t.reader_bookmark_note_delete_message,
    confirmLabel: t.dialog_delete,
    icon: FushiIcons.delete,
    destructive: true,
    nearTrigger: true,
  );
}

class _BookmarkEditDialog extends StatefulWidget {
  const _BookmarkEditDialog({required this.bookmark, required this.autoTitle});

  final Bookmark bookmark;
  final String autoTitle;

  @override
  State<_BookmarkEditDialog> createState() => _BookmarkEditDialogState();
}

class _BookmarkEditDialogState extends State<_BookmarkEditDialog> {
  late final TextEditingController _title = TextEditingController(
    text: widget.bookmark.customTitle ?? widget.autoTitle,
  );
  late final TextEditingController _note = TextEditingController(
    text: widget.bookmark.note ?? '',
  );

  @override
  void dispose() {
    _title.dispose();
    _note.dispose();
    super.dispose();
  }

  void _submit() {
    final String title = _title.text.trim();
    final String note = _note.text.trim();
    Navigator.of(context).pop<BookmarkTextEdit>((
      customTitle: title.isEmpty || title == widget.autoTitle.trim()
          ? null
          : title,
      note: note.isEmpty ? null : note,
    ));
  }

  @override
  Widget build(BuildContext context) {
    return FushiAlertDialog(
      icon: const FushiDialogHeroIcon(icon: FushiIcons.bookmark),
      title: Text(t.reader_bookmark_edit),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          FushiTextFieldControl(
            key: const ValueKey<String>('bookmark_edit_title'),
            controller: _title,
            autofocus: true,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(
              labelText: t.reader_bookmark_title_field,
              hintText: widget.autoTitle,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          FushiTextFieldControl(
            key: const ValueKey<String>('bookmark_edit_note'),
            controller: _note,
            minLines: 3,
            maxLines: 6,
            keyboardType: TextInputType.multiline,
            textInputAction: TextInputAction.newline,
            decoration: InputDecoration(
              labelText: t.reader_bookmark_note_field,
              border: const OutlineInputBorder(),
            ),
          ),
        ],
      ),
      actions: <Widget>[
        FushiDialogAction(
          label: t.dialog_cancel,
          onPressed: () => Navigator.of(context).pop(),
        ),
        FushiDialogAction(
          label: t.dialog_save,
          kind: FushiDialogActionKind.primary,
          onPressed: _submit,
        ),
      ],
    );
  }
}
