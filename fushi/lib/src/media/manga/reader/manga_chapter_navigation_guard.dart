import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/library/online_manga_unavailable.dart';
import 'package:fushi/src/media/online/online_source_error_text.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/toast_severity.dart';

/// 漫画阅读器「选章 / 换章 / 开章 / 跳章」这一类导航的唯一错误边界（BUG-5729）。
///
/// 这类导航的入口几乎都是 fire-and-forget：按钮 `() => unawaited(...)`、来源回看结束时的继续阅读、
/// 下载表变化时的自动装载、翻页撞到章边界……导航本身要先读库（相邻章、章状态、书目录）、写回选章
/// （[OnlineMangaLibraryService.selectChapter]，章已不在库里的章表上时抛 [OnlineMangaChapterNotListed]），
/// 这些预备步骤一失败，没人 await 的 Future 就成了未处理异步错误，用户什么也看不到。所以边界放在每个
/// 导航入口自己身上，调用方随便 fire-and-forget：运行期失败（[Exception]）记错误日志、给用户一条提示；
/// 编程错误（[Error]）照常上抛。
///
/// [operation] 进日志标签（`MangaFushiPage.<operation>`）；[mounted] 为 false 时只记日志不提示
/// （页面已关，提示会落到别的页面上）。
Future<void> guardMangaChapterNavigation(
  String operation,
  Future<void> Function() body, {
  required bool Function() mounted,
}) async {
  try {
    await body();
  } on Exception catch (error, stack) {
    reportMangaChapterNavigationFailure(
      operation,
      error,
      stack,
      mounted: mounted(),
    );
  }
}

/// [guardMangaChapterNavigation] 接住失败后的呈现：记日志，页面还在就弹错误提示。自带收尾逻辑的
/// 导航（换章要复位「换章中」状态）在自己的 catch 里直接调它，与别的入口同一种呈现。
void reportMangaChapterNavigationFailure(
  String operation,
  Exception error,
  StackTrace stack, {
  required bool mounted,
}) {
  ErrorLogService.instance.log('MangaFushiPage.$operation', error, stack);
  if (!mounted) return;
  FushiToast.show(
    msg: mangaChapterNavigationFailureText(error),
    severity: ToastSeverity.error,
  );
}

/// 导航失败给用户看的短句（原始异常已进错误日志）。
String mangaChapterNavigationFailureText(Exception error) => switch (error) {
  OnlineMangaChapterNotListed() => t.manga_reader_chapter_not_listed,
  final OnlineMangaUnavailable unavailable => unavailable.userMessage,
  _ => describeOnlineSourceError(error),
};
