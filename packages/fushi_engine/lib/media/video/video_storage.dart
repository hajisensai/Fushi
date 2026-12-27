import 'dart:io';

import 'package:fushi_engine/media/video/video_subtitle_source.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/foundation/engine_paths.dart';

/// 视频媒体在磁盘上的「app 拥有」副本目录（BUG-276 / TODO-365）。
///
/// 布局（均在 `<appDocDir>/` 下）：
///   - `video_covers/<sanitized uid>.jpg` —— 导入时抽帧/自带封面，或用户手动设置
///     的封面。文件名由 bookUid 派生（见 [video_import_dialog] `videoCoverFileName`），
///     路径记在 `video_books.cover_path`。
///   - `video_subtitles/<basename>` —— 用户手动导入 / 拖入 / Jimaku 下载的外挂字幕
///     （见 [video_fushi_page] `_importExternalSubtitleInner` / `_openJimakuDialog`）。
///     **扁平副本池**：单视频/播放列表换集每选一集字幕就拷一份进来，库里只记最后
///     选中那一份（`video_books.subtitle_source` / 逐条播放设置的副字幕源）。
///
/// **绝不**触碰 `VideoBooks.videoPath` / 播放列表里的视频本体路径：那是用户的原始
/// 文件，删除视频不应删用户的电影源文件（只有删除确认框勾了「同时删除本地文件」才删，
/// 见 `VideoBookRepository.deleteVideoBooksAndReclaimAssets`）。
///
/// ## 回收：受管文件账本（第 3 批 D3）
///
/// 这些副本的回收不在这里：路径列上的账本声明（fushi_core `storedPathColumnsAt` 的
/// `ledger`）让它们登记进 `managed_files` / `managed_file_refs`，属主删除 / 改值由库
/// 触发器释放引用，引用数归零后由**唯一**回收器 `ManagedFileKeeper` 删除（删前对全部
/// 路径列做权威核对，删不掉记账、不原地重试）。字幕副本是「粘性」的：库里只记最后
/// 选中的那一份，所以换字幕不释放旧副本，属主删除时它登记过的副本一并回收。封面目录
/// 顶层与三个子目录（合集封面、附加图、条目附加图）只放账本文件，对账时扫它们收孤儿
/// （`kEngineManagedSweeps`）；字幕目录不扫。
class VideoStorage {
  const VideoStorage._();

  static const String coversDirName = 'video_covers';
  static const String subtitlesDirName = 'video_subtitles';

  /// 合集**自有**封面目录名（[coversDirName] 的子目录，BUG-1211）：文件名
  /// `<collectionId>.jpg` 与成员封面 `videoCoverFileName(bookUid)` 不可能撞车（bookUid
  /// 理论上可以长得像纯数字）。
  static const String collectionCoversDirName = 'collections';

  /// 封面目录绝对路径（不创建）。TODO-935 E0：经唯一入口 [AppPaths] 派生。
  static Future<Directory> coversDir() => enginePaths.videoCoversDirectory();

  /// 合集自有封面目录绝对路径（不创建）。见 [collectionCoversDirName]。
  static Future<Directory> collectionCoversDir() async =>
      Directory(p.join((await coversDir()).path, collectionCoversDirName));

  /// **单视频**附加图（media_images，v68：散装电影 backdrop/logo/titleCard）
  /// 子目录名。文件名含 kind 后缀、放子目录不与成员封面派生名撞车。合集的附加图直接落
  /// `collections/`（与合集封面同目录）。
  static const String imagesDirName = 'images';

  /// 单视频附加图目录绝对路径（不创建）。见 [imagesDirName]。
  static Future<Directory> imagesDir() async =>
      Directory(p.join((await coversDir()).path, imagesDirName));

  /// 单本书 / 漫画 / 字幕书 / 游戏的附加图（item_images，v155）子目录名；本目录只归
  /// item_images 所有。
  static const String itemImagesDirName = 'items';

  /// 单条目附加图目录绝对路径（不创建）。见 [itemImagesDirName]。
  static Future<Directory> itemImagesDir() async =>
      Directory(p.join((await coversDir()).path, itemImagesDirName));

  /// 媒体服务器入库作品的资料图（剧海报 / 背景 / 分集剧照，BUG-5477）子目录名。
  /// 服务器图片 URL 带访问令牌，不能落库，所以下载到这里、`video_metadata_images`
  /// 记本地路径。本目录只归媒体服务器入库所有，作品移出媒体库时按作品回收。
  static const String mediaServerImagesDirName = 'media_server';

  /// 媒体服务器资料图目录绝对路径（不创建）。见 [mediaServerImagesDirName]。
  static Future<Directory> mediaServerImagesDir() async =>
      Directory(p.join((await coversDir()).path, mediaServerImagesDirName));

  /// 导入字幕目录绝对路径（不创建）。TODO-935 E0：经唯一入口 [AppPaths] 派生。
  static Future<Directory> subtitlesDir() =>
      enginePaths.videoSubtitlesDirectory();

  /// Deletes the temp cache directory used for extracted embedded subtitles of
  /// [videoPath]. This only touches Fushi's derived temp cache, never the
  /// original video file.
  static Future<bool> deleteEmbeddedSubtitleCacheForVideoPath(
    String? videoPath,
  ) async {
    if (videoPath == null || videoPath.isEmpty) return false;
    final Directory cacheDir = await embeddedSubtitleCacheDir(videoPath);
    if (!await cacheDir.exists()) return false;
    try {
      await cacheDir.delete(recursive: true);
      return true;
    } catch (_) {
      return false;
    }
  }
}
