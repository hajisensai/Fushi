import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/library/online_manga_unavailable.dart';
import 'package:fushi/src/media/online/online_source_error_text.dart';

/// 在线漫画（书架条目 / 开章 / 选章 / 换章）失败给用户看的短句，全模块只此一份（BUG-5729）。
///
/// 库层的类型化失败各有专门文案：章已不在章表（[OnlineMangaChapterNotListed]）、条目不可用
/// （[OnlineMangaUnavailable.userMessage]，按原因归一）；其余交给通用的 [describeOnlineSourceError]。
/// 作品页开章、阅读器直读开章、阅读器选章 / 换章都走这里，同一种失败在哪个入口冒出来都是同一句话，
/// 新增的库层失败类型也只在这里补一支。原始异常由调用方另记错误日志。
String onlineMangaFailureText(Object error) => switch (error) {
  OnlineMangaChapterNotListed() => t.manga_reader_chapter_not_listed,
  final OnlineMangaUnavailable unavailable => unavailable.userMessage,
  _ => describeOnlineSourceError(error),
};
