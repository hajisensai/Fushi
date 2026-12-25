/// 在 Fushi 里手动把 Kavita 的章标成已读 / 未读：EPUB 与漫画共用的唯一入口。
///
/// 刚关掉的书可能还有一次推送挂着。标记若绕过它直接写，迟到的答复会把一致的页记回旧页、旧会话
/// 剩下的页还会接着推，等于用户的标记被撤销。所以标记也接手这几章的写入
/// （[RemoteProgressOwnership.take]，旧会话没发出去的从此作废），并排在在途的写入之后：标记与
/// 对齐本地都做完，才轮到后面的写入与等着读服务器的新会话。
library;

import 'package:fushi_engine/media/kavita/kavita_api.dart';

import 'package:fushi/src/media/kavita/kavita_progress_sync.dart';
import 'package:fushi/src/media/remote_progress_ownership.dart';

/// 服务器答复之后对齐本地（[confirmed] = 服务器标成了）。返回两侧从此一致的页
/// （chapterId → 页），没有本地副本、没标成的章不在里面。
typedef KavitaMarkAligner =
    Future<Map<int, int>> Function({required bool confirmed});

/// 服务器没标成的原因。
typedef KavitaMarkFailure = ({Object error, StackTrace stack});

/// 先写服务器、再 [align]，返回服务器那一侧的失败（null = 标成了）；[align] 抛的照常抛出。
Future<KavitaMarkFailure?> markKavitaChapters({
  required KavitaApi api,
  required int seriesId,
  required List<int> chapterIds,
  required bool read,
  required KavitaMarkAligner align,
}) {
  final Map<int, RemoteProgressOwnership> owned =
      <int, RemoteProgressOwnership>{
        for (final int id in chapterIds)
          id: KavitaProgressSync.takeOwnership(api, id),
      };
  return RemoteProgressOwnership.serializedAll(owned.values, () async {
    KavitaMarkFailure? failure;
    try {
      if (read) {
        await api.markChaptersRead(seriesId: seriesId, chapterIds: chapterIds);
      } else {
        await api.markChaptersUnread(
          seriesId: seriesId,
          chapterIds: chapterIds,
        );
      }
    } on Object catch (error, stack) {
      failure = (error: error, stack: stack);
    }
    final Map<int, int> agreed = await align(confirmed: failure == null);
    agreed.forEach((int id, int page) => owned[id]?.confirmAgreed(page));
    return failure;
  });
}
