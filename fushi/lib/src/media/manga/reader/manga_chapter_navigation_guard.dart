import 'package:fushi/src/media/manga/library/online_manga_failure_text.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 漫画阅读器「选章 / 换章 / 开章 / 跳章」这一类导航的唯一错误边界（BUG-5729）。
///
/// 这类导航的入口几乎都是 fire-and-forget：按钮 `() => unawaited(...)`、来源回看结束时的继续阅读、
/// 下载表变化时的自动装载、翻页撞到章边界……导航本身要先读库（相邻章、章状态、书目录）、写回选章
/// （[OnlineMangaLibraryService.selectChapter]，章已不在库里的章表上时抛 [OnlineMangaChapterNotListed]），
/// 这些预备步骤一失败，没人 await 的 Future 就成了未处理异步错误，用户什么也看不到。所以边界放在每个
/// 导航入口自己身上，调用方随便 fire-and-forget：运行期失败（[Exception]）记错误日志、给用户一条提示；
/// 编程错误（[Error]）照常上抛。
///
/// [operation] 进日志标签（`MangaFushiPage.<operation>`；[reportMangaChapterNavigationFailure] 的 `source` 可换前缀）；[mounted] 为 false 时只记日志不提示
/// （页面已关，提示会落到别的页面上）。
///
/// [onFailure]：失败后入口自己要撤掉的状态（翻页撞章边界时攒在翻页队列里的步数——它们都是冲着这次
/// 失败的换章去的，留着就是每步再撞一次、再弹一次错）。[notice]：会被反复触发的入口（下载表每变一次
/// 就试着装载一次）用它把同一件事的同一种失败压成一条提示；日志照记。[succeeded]：body 正常返回后这件事
/// 是否真的办成了（自动装载可能什么也没做就返回），办成了就清掉 [notice] 里这件事的失败记录，以后它再
/// 失败照常提示。
Future<void> guardMangaChapterNavigation(
  String operation,
  Future<void> Function() body, {
  required bool Function() mounted,
  void Function()? onFailure,
  MangaNavigationNoticeOnce? notice,
  String noticeScope = '',
  bool Function()? succeeded,
}) async {
  try {
    await body();
    if (notice != null && succeeded != null && succeeded()) {
      notice.forget(noticeScope);
    }
  } on Exception catch (error, stack) {
    onFailure?.call();
    reportMangaChapterNavigationFailure(
      operation,
      error,
      stack,
      mounted: mounted(),
      notice: notice,
      noticeScope: noticeScope,
    );
  }
}

/// 同一件事（[claim] 的 `scope`，如章 key）的同一种失败只提示一次；这件事成功过一次（[forget]）就重新计。
class MangaNavigationNoticeOnce {
  final Map<String, Set<String>> _shown = <String, Set<String>>{};

  /// 第一次见到（[scope], [text]）返回 true（该提示），之后都返回 false。
  bool claim(String scope, String text) =>
      _shown.putIfAbsent(scope, () => <String>{}).add(text);

  /// [scope] 这件事成功了：之后它再失败照常提示。
  void forget(String scope) => _shown.remove(scope);
}

/// [guardMangaChapterNavigation] 接住失败后的呈现：记日志，页面还在就弹错误提示。自带收尾逻辑的
/// 导航（换章要复位「换章中」状态）在自己的 catch 里直接调它，与别的入口同一种呈现。
void reportMangaChapterNavigationFailure(
  String operation,
  Exception error,
  StackTrace stack, {
  required bool mounted,
  MangaNavigationNoticeOnce? notice,
  String noticeScope = '',
  String source = 'MangaFushiPage',
}) {
  ErrorLogService.instance.log('$source.$operation', error, stack);
  if (!mounted) return;
  final String text = onlineMangaFailureText(error);
  if (notice != null && !notice.claim(noticeScope, text)) return;
  FushiToast.show(msg: text, severity: ToastSeverity.error);
}
