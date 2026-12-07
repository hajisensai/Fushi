// 书卡（小说 / 漫画）长按 / 右键菜单里的有声入口。
//
// 拍板 Ew0AxAgycu 方案 a（设计稿 a-import-first）：手里已有成品有声文件的人最多，
// 「导入」是主入口、放最上面；「制作」（小说的有声书工作室 / 漫画的有声漫画工作台）
// 紧随其后、同为工作台级，两者都不再进「更多」。第一项画主色，其余同级项画中性色
// （[DialogWorkbenchAction.emphasized]）。
//
// 只管菜单构建（顺序、层级、外观主次）；各入口点下去走的仍是原来的流程，回调由
// 书架页传进来。合集详情页的成员卡复用同一份书卡菜单（BUG-2969），顶替书卡的有声书卡
// 也由同一张登记表派生（[BookMenuAction]，BUG-5827），所以几处一致。
//
// 独立成 part 而非单独的库：它要用 [DialogWorkbenchAction]（media_item_dialog_page
// 在 lib/ 的 import 大环里），单独成库会让大环多一个文件
// （test/build/import_cycle_guard_test.dart）。
part of '../reader_fushi_history_page.dart';

/// 按「导入在上、制作紧随」排好的有声工作台入口；回调为 null 的入口不出现。
///
/// * [importAudiobook]：小说「导入有声书」（按正文匹配字幕的导入对话框）；
/// * [reimportAudiobook]：有声书卡「重新导入」（音频 + 字幕两半；书已有有声书时它占
///   「导入」位，BUG-5827）；
/// * [makeAudiobook]：小说「制作有声书」（TTS 有声书工作室）；
/// * [importMangaAudio]：漫画「导入漫画有声」（选成品清单登记，与工作台里
///   「导入漫画有声」步骤同一个函数）；
/// * [openMangaWorkbench]：有声漫画工作台，[mangaWorkbenchStatus] 是它的进度副行。
List<DialogWorkbenchAction> bookCardAudioWorkbenchActions({
  VoidCallback? importAudiobook,
  VoidCallback? reimportAudiobook,
  VoidCallback? makeAudiobook,
  VoidCallback? importMangaAudio,
  VoidCallback? openMangaWorkbench,
  Future<String?> Function()? mangaWorkbenchStatus,
}) {
  final List<DialogWorkbenchAction> actions = <DialogWorkbenchAction>[];
  void add(
    String label,
    IconData icon,
    VoidCallback onPressed, {
    String? subtitle,
    Future<String?> Function()? loadStatus,
  }) => actions.add(
    DialogWorkbenchAction(
      label: label,
      icon: icon,
      subtitle: subtitle,
      loadStatus: loadStatus,
      onPressed: onPressed,
      // 只有排在最上面的那一项画主色。
      emphasized: actions.isEmpty,
    ),
  );

  // 导入在上（主入口）。
  if (importAudiobook != null) {
    add(t.audiobook_import, FushiIcons.audiobook, importAudiobook);
  }
  if (reimportAudiobook != null) {
    add(t.srt_book_reimport, Icons.headphones_outlined, reimportAudiobook);
  }
  if (importMangaAudio != null) {
    add(t.manga_audio_import, FushiIcons.importFile, importMangaAudio);
  }
  // 制作紧随（同级）。
  if (makeAudiobook != null) {
    add(t.audiobook_studio_title, FushiIcons.voice, makeAudiobook);
  }
  if (openMangaWorkbench != null) {
    add(
      t.manga_audio_workbench_title,
      FushiIcons.audiobook,
      openMangaWorkbench,
      subtitle: t.manga_audio_workbench_not_started,
      loadStatus: mangaWorkbenchStatus,
    );
  }
  return actions;
}

/// 独立字幕书卡（正文由字幕生成 / 没有书行，非配对行）的「重新导入」：它没有有声书工作室
/// 同组，不进有声工作台，仍是原来那一项（内容组，落在「更多」里）。有声入口的文案只在
/// 本文件排（守卫 `test/pages/book_card_audio_actions_test.dart`），所以它也在这里建。
DialogQuickAction standaloneSrtReimportAction(VoidCallback onPressed) =>
    DialogQuickAction(
      label: t.srt_book_reimport,
      icon: Icons.headphones_outlined,
      onPressed: onPressed,
    );
