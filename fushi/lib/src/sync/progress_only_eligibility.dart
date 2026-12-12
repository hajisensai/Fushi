import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_shelf_row.dart'
    show onlineMangaBookKeyOf;
import 'package:fushi/src/sync/interconnect_book_progress_sync.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/external_video.dart'
    show kExternalVideoBookUidPrefix;
import 'package:fushi_engine/media/video/video_member_file.dart'
    show videoPathLacksSingleMediaFile;
import 'package:fushi_engine/sync/online_novel_book.dart'
    show isLnReaderOnlineBookMetadata;

/// 互联 host 的 progress-only 记录（设计稿
/// `docs/specs/2026-11-28-progress-only-books-design.md` §6.1）：哪些本地条目可以请 host
/// 替它记进度（`createProgressOnly`）。sweep、退出条目同步、对比弹窗与 CLI 镜像都只问这里。
///
/// 判据是「两台设备各自有一份同样的本地文件、键跨设备一致」：书级进度 / 播放位置只收本地内容
/// 条目，在线源条目（在线漫画任一运行时、在线小说）不收；键按本机路径派生的条目（外部打开视频、
/// 纯字幕书 uid）不收——别的设备不会用同一个键来问。例外是在线源章节式漫画的**章状态**
/// （[progressOnlyEligibleMangaChapters]，§7）：每章自带跨设备一致的身份，单独一种记录。

/// 这本书能不能请 host 记 progress-only 进度。
///
/// - 互联书级 wire 键就是本机键（[InterconnectBookProgressSync.hostBookKeyOf]）：互联
///   收下的漫画行 host 本来就有（按对端键），章节式的不走书级进度；
/// - 不是在线源条目：不是任何运行时的 [OnlineMangaLibraryEntry]（Mihon / Aidoku / 互联 /
///   网页 / Kavita），也不是在线小说（[isLnReaderOnlineBookMetadata]）。
///
/// 于是剩下本地 EPUB、PDF、本地漫画卷 / mokuro。
bool progressOnlyEligibleBook(EpubBookRow book) {
  if (InterconnectBookProgressSync.hostBookKeyOf(book) != book.bookKey) {
    return false;
  }
  if (OnlineMangaLibraryEntry.tryParse(book.sourceMetadata) != null) {
    return false;
  }
  return !isLnReaderOnlineBookMetadata(book.sourceMetadata);
}

/// 这本在线源章节式漫画能不能请 host 记 progress-only **章状态**（设计稿同上 §7）。
///
/// 书级位置对在线漫画不收（只是「当前章第几页」，不带章身份，BUG-5352），但每章状态自带身份
/// `(书键, 章键)`。收的是身份跨设备一致、而且源站自己不存阅读进度的运行时：
/// - [OnlineMangaRuntimeKind.mihon]：书键由扩展包名 / 源 id / 作品键派生，章键 = 章 url；
/// - [OnlineMangaRuntimeKind.web]：书键由站点 host / 随包站点规则推出的作品身份派生，章键 =
///   规则推出的章身份或章节 URL。
///
/// 不收：[OnlineMangaRuntimeKind.aidoku]（运行时已整体移除，只剩冻结的旧书架行）、
/// [OnlineMangaRuntimeKind.kavita]（源 id 是每台设备各自的服务器配置 id，进度本来就回写 Kavita
/// 服务器）、[OnlineMangaRuntimeKind.interconnect]（host 本来就有这部作品，走既有章级同步）。
///
/// 另要求书架行是章节式作品、`bookKey` 正是按身份派生的那个键（[onlineMangaBookKeyOf]）——推不回来
/// 的键别的设备不会用来问，发了只会在 host 上留一条没人认领的记录。wire 键就是这一行的 `bookKey`。
bool progressOnlyEligibleMangaChapters(EpubBookRow book) {
  if (book.uid.isEmpty || book.bookKey.isEmpty) return false;
  if (book.progressShape is! MangaChapteredProgress) return false;
  final OnlineMangaLibraryEntry? entry = OnlineMangaLibraryEntry.tryParse(
    book.sourceMetadata,
  );
  if (entry == null) return false;
  final bool deviceIndependent = switch (entry.runtime) {
    OnlineMangaRuntimeKind.mihon || OnlineMangaRuntimeKind.web => true,
    OnlineMangaRuntimeKind.aidoku ||
    OnlineMangaRuntimeKind.kavita ||
    OnlineMangaRuntimeKind.interconnect => false,
  };
  return deviceIndependent && onlineMangaBookKeyOf(entry) == book.bookKey;
}

/// 这本有声书能不能请 host 记 progress-only 断点：本地 `audiobooks` 行即可（身份 =
/// `bookKey`，正文书按书名派生的键，跨设备一致）。纯字幕书（身份 = 每台设备各自的
/// `srt_books.uid`）与只有断点偏好的键（从 host 流式听的远端有声书）不传进来，也就不收。
bool progressOnlyEligibleAudiobook(AudiobookRow row) => row.bookKey.isNotEmpty;

/// 一条 `VideoBooks` 行是不是**本地单文件**视频：不是流媒体（`streamSpecJson` / 网络流地址
/// / `.strm`）、不是原盘成员（[videoPathLacksSingleMediaFile]）、不是多集播放列表。互联上传
/// 视频与 progress-only 判据共用这一份。`videoPath` 是存储形态（可带根前缀），先经
/// [rootRegistry] 解析成本机路径再判。
bool isSingleFileLocalVideo(VideoBookRow v) {
  if (v.streamSpecJson != null) return false;
  if (v.playlistJson != null) return false;
  return !videoPathLacksSingleMediaFile(
    rootRegistry.localPathOrEmpty(v.videoPath),
  );
}

/// 这条视频能不能请 host 记 progress-only 断点：本地单文件视频（[isSingleFileLocalVideo]），
/// 且 uid 按文件名派生（`video/<name>`）——外部打开的 `video/ext/<路径哈希>` 每台设备不同，
/// 不收。只记整条（第 0 集）。
bool progressOnlyEligibleVideo(VideoBookRow v) =>
    isSingleFileLocalVideo(v) &&
    !v.bookUid.startsWith(kExternalVideoBookUidPrefix);
