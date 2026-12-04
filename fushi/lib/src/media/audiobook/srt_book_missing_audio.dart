import 'dart:convert';

import 'package:fushi/src/media/import/srt_book_attach_epub.dart'
    show srtBookCanAttachEpub;
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_engine/foundation/pref_store.dart';

/// 反馈 IHgBrvHizT：书架上「音频文件丢失」的字幕书卡怎么收场。
///
/// 以前断链只有一条出路「重新定位文件」，错误态副行恒显示、关不掉。现在多两条，
/// 都**可撤销**、都保留原音频路径：
///
/// - **不再提示**（[dismiss] / [undismiss]）：只隐藏警告，音频路径一字不动。
///   记住的是「对哪一组路径」关的提示——偏好值就是那组路径的 JSON。路径一变
///   （重新定位、重新导入）旧的关闭自然失效，新的断链会重新提示，不需要任何
///   清理时机。
/// - **转成纯字幕书**（[convertToSubtitleOnly] / [restoreAudio]）：清空行上的
///   `audio_paths_json` 与 `audio_root`，书按普通字幕书出卡、打开不再起有声书会话；
///   两列原值先存进本机偏好，菜单里「恢复音频」原样写回（两边对称：旧目录模式行
///   的 `audio_root` 标记跟着回来，否则启动修复会按目录把列表填回去、删除也会把
///   目录扫描出来的文件当成这本书的原件）。
///
/// 两个偏好键都只属于这台设备（值是本机文件路径 / 「dismissed」词元），
/// `PortableSettingsPolicy` 按词元 `paths` / `dismissed` 判为不可移植，不会跟设置同步走。
///
/// 判定只看登记的文件列表（`audioPaths`），与断链判定同一口径；旧目录模式行在启动
/// 修复落表后同样有这张表。
class SrtBookMissingAudio {
  SrtBookMissingAudio({
    required PrefStore prefs,
    required SrtBookRepository repository,
    bool Function(String path)? exists,
  }) : _prefs = prefs,
       _repository = repository,
       _exists = exists;

  final PrefStore _prefs;
  final SrtBookRepository _repository;
  final bool Function(String path)? _exists;

  /// 「对这组路径不再提示」的偏好键；值 = 关闭时那组路径的 JSON。
  static String dismissedPrefKey(String uid) =>
      'srt_book_audio_missing_dismissed_$uid';

  /// 转成纯字幕书时暂存的原音频登记；值 = `{"audioPaths": [...], "audioRoot": ...}`
  /// （旧版只存路径数组，照样能读），空串 = 没有暂存。
  static String detachedPathsPrefKey(String uid) =>
      'srt_book_detached_audio_paths_$uid';

  /// 行上登记的文件列表里是否有任一断链（不看是否关过提示）。
  bool hasMissingAudio(SrtBook book) {
    final List<String>? paths = book.audioPaths;
    if (paths == null || paths.isEmpty) return false;
    return AudiobookStorage.hasMissingPaths(paths, exists: _exists);
  }

  /// 用户是否对**当前这组**路径关过提示。
  bool isDismissed(SrtBook book) {
    final List<String>? paths = book.audioPaths;
    if (paths == null || paths.isEmpty) return false;
    final Object? stored = _prefs.getPref(dismissedPrefKey(book.uid));
    return stored is String && stored.isNotEmpty && stored == jsonEncode(paths);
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
  List<String>? detachedAudioPaths(SrtBook book) =>
      _detachedAudio(book)?.audioPaths;

  /// 暂存的原音频登记（两列）；条件同 [detachedAudioPaths]。
  ({List<String> audioPaths, String? audioRoot})? _detachedAudio(SrtBook book) {
    final List<String>? current = book.audioPaths;
    if (current != null && current.isNotEmpty) return null;
    final String? root = book.audioRoot;
    if (root != null && root.isNotEmpty) return null;
    final Object? stored = _prefs.getPref(detachedPathsPrefKey(book.uid));
    if (stored is! String || stored.isEmpty) return null;
    final Object? decoded = jsonDecode(stored);
    final Object? rawPaths;
    final Object? rawRoot;
    if (decoded is Map) {
      rawPaths = decoded[_detachedPathsField];
      rawRoot = decoded[_detachedRootField];
    } else {
      // 旧版暂存值：只有路径数组。
      rawPaths = decoded;
      rawRoot = null;
    }
    if (rawPaths is! List) return null;
    final List<String> paths = rawPaths.whereType<String>().toList();
    if (paths.isEmpty) return null;
    return (
      audioPaths: paths,
      audioRoot: rawRoot is String && rawRoot.isNotEmpty ? rawRoot : null,
    );
  }

  static const String _detachedPathsField = 'audioPaths';
  static const String _detachedRootField = 'audioRoot';

  /// 不再提示当前这组断链路径。
  Future<void> dismiss(SrtBook book) async {
    final List<String>? paths = book.audioPaths;
    if (paths == null || paths.isEmpty) return;
    await _prefs.setPref(dismissedPrefKey(book.uid), jsonEncode(paths));
  }

  /// 撤销 [dismiss]：恢复提示。
  Future<void> undismiss(SrtBook book) =>
      _prefs.setPref(dismissedPrefKey(book.uid), '');

  /// 转成纯字幕书：先暂存原登记（文件列表 + 目录标记）、再清行上的两列（反过来
  /// 一旦清完写暂存失败，原路径就再也找不回）。成功后 [book] 的内存副本同步清空，
  /// 返回是否真写了行。
  Future<bool> convertToSubtitleOnly(SrtBook book) async {
    if (!canConvertToSubtitleOnly(book)) return false;
    final String? root = book.audioRoot;
    await _prefs.setPref(
      detachedPathsPrefKey(book.uid),
      jsonEncode(<String, Object>{
        _detachedPathsField: List<String>.of(book.audioPaths!),
        if (root != null && root.isNotEmpty) _detachedRootField: root,
      }),
    );
    final bool written = await _repository.clearAudio(book.uid);
    if (written) {
      book.audioPaths = null;
      book.audioRoot = null;
    }
    return written;
  }

  /// 撤销 [convertToSubtitleOnly]：把暂存的两列原样写回行上，再清暂存。
  Future<bool> restoreAudio(SrtBook book) async {
    final ({List<String> audioPaths, String? audioRoot})? detached =
        _detachedAudio(book);
    if (detached == null) return false;
    final bool written = await _repository.restoreAudio(
      book.uid,
      audioPaths: detached.audioPaths,
      audioRoot: detached.audioRoot,
    );
    if (!written) return false;
    book.audioPaths = detached.audioPaths;
    book.audioRoot = detached.audioRoot;
    await _prefs.setPref(detachedPathsPrefKey(book.uid), '');
    return true;
  }
}
