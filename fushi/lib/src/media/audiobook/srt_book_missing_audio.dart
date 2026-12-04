import 'package:fushi/src/media/import/srt_book_attach_epub.dart'
    show srtBookCanAttachEpub;
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart'
    show StoredPathElement, rootRegistry;

/// 反馈 IHgBrvHizT：书架上「音频文件丢失」的字幕书卡怎么收场。
///
/// 以前断链只有一条出路「重新定位文件」，错误态副行恒显示、关不掉。现在多两条，
/// 都**可撤销**、都保留原音频路径：
///
/// - **不再提示**（[dismiss] / [undismiss]）：只隐藏警告，音频路径一字不动。
///   记住的是「对哪一组路径」关的提示（`srt_books.audio_missing_dismissed_paths_json`）。
///   路径一变（重新定位、重新导入）旧的关闭自然失效，新的断链会重新提示，不需要任何
///   清理时机。
/// - **转成纯字幕书**（[convertToSubtitleOnly] / [restoreAudio]）：清空行上的
///   `audio_paths_json`，书按普通字幕书出卡、打开不再起有声书会话；原路径暂存在同一行的
///   `detached_audio_paths_json`，菜单里「恢复音频」原样写回。
///
/// v183（I1）前这两样存在 `srt_book_audio_missing_dismissed_` /
/// `srt_book_detached_audio_paths_` 两个偏好键族里，状态与它描述的行分居两处；现在是
/// 行上的两列，删书随行消失，转换与暂存是同一条 UPDATE。
///
/// 只对 files 模式（`audioPaths`）生效，与断链判定同一口径；目录模式不在范围内。
class SrtBookMissingAudio {
  SrtBookMissingAudio({
    required SrtBookRepository repository,
    bool Function(String path)? exists,
  }) : _repository = repository,
       _exists = exists;

  final SrtBookRepository _repository;
  final bool Function(String path)? _exists;

  /// 行上登记的文件列表里是否有任一断链（不看是否关过提示）。
  bool hasMissingAudio(SrtBook book) {
    final List<String>? paths = book.audioPaths;
    if (paths == null || paths.isEmpty) return false;
    return AudiobookStorage.hasMissingPaths(paths, exists: _exists);
  }

  /// 用户是否对**当前这组**路径关过提示（按库里的路径元素比，不按本机视图）。
  bool isDismissed(SrtBook book) {
    final List<StoredPathElement>? paths = book.storedAudioPaths;
    if (paths == null || paths.isEmpty) return false;
    final List<StoredPathElement>? dismissed = book.audioMissingDismissedPaths;
    return dismissed != null && _samePaths(dismissed, paths);
  }

  static bool _samePaths(List<StoredPathElement> a, List<StoredPathElement> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// 书架卡要不要画「音频文件丢失」错误态。
  ///
  /// [hasMissing] 是调用方已经算好的断链结论（书架卡传
  /// `srtBookMissingAudioUidsProvider` 的缓存结果，不在 build 里同步探盘）；不传时现探。
  bool showsWarning(SrtBook book, {bool? hasMissing}) =>
      (hasMissing ?? hasMissingAudio(book)) && !isDismissed(book);

  /// 「转成纯字幕书」能不能给：音频断链，且不是 EPUB 有声书的配对行。
  ///
  /// 配对行（uid = `srtbook_epub_<bookKey>`）的同一批音频路径还登记在 `audiobooks`
  /// 行上，会话启动器优先读那一行；只清 srt 行等于半转换，所以配对行只给「不再提示」。
  bool canConvertToSubtitleOnly(SrtBook book) =>
      hasMissingAudio(book) && srtBookCanAttachEpub(book);

  /// 转成纯字幕书时暂存的原路径；没有暂存、或行上又有了音频（重新导入 / 重新定位）
  /// 时返回 null——此时「恢复音频」没有意义，不给。
  List<StoredPathElement>? detachedAudioPaths(SrtBook book) {
    final List<StoredPathElement>? current = book.storedAudioPaths;
    if (current != null && current.isNotEmpty) return null;
    final String? root = book.audioRoot;
    if (root != null && root.isNotEmpty) return null;
    final List<StoredPathElement>? paths = book.detachedAudioPaths;
    return paths == null || paths.isEmpty ? null : paths;
  }

  /// 不再提示当前这组断链路径（仓库按行上登记的那组路径元素记，读不出 / 本机解析不了的路径
  /// 也记得住）。
  Future<void> dismiss(SrtBook book) async {
    final List<StoredPathElement>? paths = book.storedAudioPaths;
    if (paths == null || paths.isEmpty) return;
    final List<StoredPathElement>? dismissed = await _repository
        .setAudioMissingDismissed(book.uid, dismissed: true);
    if (dismissed != null) book.audioMissingDismissedPaths = dismissed;
  }

  /// 撤销 [dismiss]：恢复提示。
  Future<void> undismiss(SrtBook book) async {
    if (await _repository.setAudioMissingDismissed(
          book.uid,
          dismissed: false,
        ) !=
        null) {
      book.audioMissingDismissedPaths = null;
    }
  }

  /// 转成纯字幕书：暂存原路径并清行上的音频列（同一条 UPDATE）。成功后 [book] 的内存
  /// 副本同步，返回是否真写了行。
  Future<bool> convertToSubtitleOnly(SrtBook book) async {
    if (!canConvertToSubtitleOnly(book)) return false;
    final List<StoredPathElement>? detached = await _repository.detachAudio(
      book.uid,
    );
    if (detached == null) return false;
    book
      ..audioPaths = null
      ..storedAudioPaths = null
      ..detachedAudioPaths = detached;
    return true;
  }

  /// 撤销 [convertToSubtitleOnly]：把暂存的原路径写回行上并清暂存（同一条 UPDATE）。
  Future<bool> restoreAudio(SrtBook book) async {
    if (detachedAudioPaths(book) == null) return false;
    final List<StoredPathElement>? restored = await _repository
        .restoreDetachedAudio(book.uid);
    if (restored == null) return false;
    book
      ..storedAudioPaths = restored
      ..audioPaths = rootRegistry.localPathsOrEmpty(restored)
      ..audioRoot = null
      ..detachedAudioPaths = null;
    return true;
  }
}
