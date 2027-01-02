/// 视频封面抽取器：视频书架封面的**初始落盘产线**（导入/扫描期）。
///
/// 审计 §1-A（目录归属）：这批封面逻辑原先住在
/// `utils/misc/desktop_audio_clipper.dart`（音频剪辑工具文件，与封面无关），
/// 现迁到 `media/video/`。**通用单帧抓取原语**（`buildFfmpegFrameArgs` /
/// `extractVideoFrameViaFfmpeg`）留在原文件——它同时服务制卡截图
/// （`immersion_mining_engine.dart`）与进度条缩略图预览
/// （`video_thumbnail_preview_controller.dart`），不是封面专属；本文件只
/// 消费它做「无内嵌封面时退回抽帧」。
///
/// 覆盖三条初始封面来源（输出统一为
/// `<documents>/video_covers/<sanitize(bookUid)>.jpg`，与手动/刮削封面同目录
/// 同命名，红线：目录名与文件名派生冻结不动）：
///   1. 容器内嵌封面（mkv `cover.*` 附件 / mp4 attached_pic 海报）；
///   2. ffmpeg 抽帧（默认 10s 起按候选时刻跳过黑场帧，BUG-3044；播放列表遍历到
///      首个可用集）；
///   3. 远端缩略图 URL 下载（流媒体书，如 YouTube hqdefault）。
///
/// 与 `MediaCoverService` 的分工：本文件的 **ffmpeg 两条路**（内嵌封面 / 抽帧）
/// 是导入期首写——写盘方是 ffmpeg 子进程、直接以目标路径为输出，Dart 侧无字节可
/// 交给收口，属于 `media_cover_write_guard_test.dart` 的记录在案豁免。**Dart 侧
/// 有字节的路（[downloadVideoCoverToPath]）不在豁免内**，一律走
/// `MediaCoverService.applyCoverBytes` 收口（原子落盘 + 双键驱逐）：它被番剧下载
/// 重放、流媒体换封面、导入弹窗重取三处**覆盖写**复用，按首写豁免裸写就是
/// BUG-1118。该豁免的边界由守卫**逐函数**钉死，不再是整文件放行（BUG-1394）。
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart'
    show FfcDecodedImage, FfcInterpolation, FushiComputeImage;
import 'package:fushi_core/fushi_core.dart'
    show StoredPath, UriPath, storedPathNamingText, runIsolateWithRoots;
import 'package:fushi_engine/media/cover_file_writer.dart';
import 'package:fushi_engine/media/media_extensions.dart'
    show isAudioOnlyMediaPath, kPlaylistManifestExtensions;
import 'package:fushi_engine/media/video/scraper/sidecar_scanner.dart';
import 'package:fushi_engine/media/metadata/image_download.dart'
    show
        CoverDownloadDeadline,
        fetchCoverImageResponse,
        kCoverImageDownloadTimeout,
        looksLikeImageBytes;
import 'package:fushi_engine/media/video/bluray/bluray_source.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi_engine/media/video/media_path_probe.dart'
    show awaitMediaPathExists;
import 'package:fushi_engine/media/video/strm_file.dart'
    show lacksLocalMediaFile;
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart'
    show extractVideoFrameViaFfmpeg;
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/utils/misc/safe_file_name.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/utils/net/app_http.dart';

/// Builds the ffmpeg argument list to extract the **embedded cover art** of a
/// video container (e.g. an mkv with a `cover.jpg`/`cover.png` attachment, or an
/// mp4 with an `attached_pic` poster) into [outputPath]. Pure (no IO) so it is
/// unit-testable.
///
/// `-map 0:v:disp:attached_pic` selects **only** the video stream(s) whose
/// disposition is `attached_pic` — the cover art. Crucially there is **no**
/// trailing `?`: when the input has no cover art the map matches no stream and
/// ffmpeg exits non-zero **without writing any file**, so the caller can tell
/// "no embedded cover" apart from "extracted a cover" and fall back to a frame
/// grab. (A trailing `?` would make ffmpeg silently fall through to the main
/// video's first frame, defeating the prefer-embedded distinction.)
///
/// Matroska stores cover art as a file **attachment** (`filename=cover.*`,
/// `mimetype=image/*`); ffmpeg surfaces it as a video stream tagged
/// `(attached pic)` with the `attached_pic` disposition, which this selector
/// matches. `-vcodec copy` is intentionally **not** used: re-encoding to the
/// output extension (jpg) normalises png/webp/etc. covers to a uniform thumbnail
/// the shelf can display, same as the frame-grab path.
List<String> buildFfmpegEmbeddedCoverArgs({
  required String inputPath,
  required String outputPath,
}) {
  return <String>[
    '-y',
    '-i',
    inputPath,
    '-an',
    '-map',
    '0:v:disp:attached_pic',
    '-frames:v',
    '1',
    '-update',
    '1',
    outputPath,
  ];
}

/// Extracts the **embedded cover art** of the video [inputPath] into
/// [outputPath] via ffmpeg (see [buildFfmpegEmbeddedCoverArgs]). Returns
/// [outputPath] if a cover was written, else null — null specifically means
/// "this container has no embedded cover art" (the map matched no stream), so
/// the import flow falls back to [extractVideoFrameViaFfmpeg].
///
/// Mirrors [extractVideoFrameViaFfmpeg]: bounded timeout, drops partial output
/// on timeout, never throws for the caller (no ffmpeg on mobile / no cover both
/// yield null, not a crash). A non-zero ffmpeg exit (no matching cover stream)
/// is treated as "no cover", not fatal.
Future<String?> extractEmbeddedVideoCoverViaFfmpeg({
  required String inputPath,
  required String outputPath,
  // BUG-1867：best-effort 后台产线（书架封面回填）把「这文件给不出封面」降级成诊断
  // 日志，与下游 [extractVideoFrameViaFfmpeg] 的同名开关同级同义。用户主动触发的
  // 导入/换封面路径保持默认 false。
  bool diagnosticOnly = false,
}) async {
  // BUG-5605 审查后修正：导入 / 换封面 / 回填是必达路径——无时限异步检查，网络盘冷挂载
  // 首个 stat 慢就等它答复，不静默返回 null（有界探测只给推测性路径）。
  if (!await awaitMediaPathExists(inputPath)) return null;
  // BUG-2496：与 [extractVideoFrameViaFfmpeg] 同款——ffmpeg 写 staged 文件，校验是
  // 完整图片后原子发布。原实现让 ffmpeg 直写 outputPath，且非零退出只要文件非空就
  // 当成功：损坏的 attached_pic 解码到一半报错退出，留下的半截 JPEG 照样被当封面。
  final File staged = File(stagedCoverPath(outputPath));
  try {
    staged.parent.createSync(recursive: true);
    final FfmpegRunResult result = await resolveFfmpegBackend().run(
      buildFfmpegEmbeddedCoverArgs(
        inputPath: inputPath,
        outputPath: staged.path,
      ),
      const Duration(seconds: 30),
    );
    final int? code = result.returnCode;
    // No-cover containers exit non-zero ("Stream map matches no streams") and
    // write nothing; a timeout (null code) or a write that stopped midway
    // leaves a staged file that must not survive. Publishing validates the
    // bytes, so "wrote something" is no longer mistaken for "wrote a cover".
    if (code != null && staged.existsSync() && staged.lengthSync() > 0) {
      try {
        await publishStagedCoverFile(staged: staged, destPath: outputPath);
        return outputPath;
      } on CoverImageInvalidException catch (e, stack) {
        _logEmbeddedCoverFailure(e, stack, diagnosticOnly: diagnosticOnly);
        return null;
      }
    }
    if (staged.existsSync()) {
      try {
        staged.deleteSync();
      } catch (_) {}
    }
    return null;
  } on ProcessException catch (e, stack) {
    _logEmbeddedCoverFailure(e, stack, diagnosticOnly: diagnosticOnly);
    return null;
  } catch (e, stack) {
    _logEmbeddedCoverFailure(e, stack, diagnosticOnly: diagnosticOnly);
    return null;
  }
}

/// BUG-1867：内嵌封面这一步的异常（ffmpeg 起不来 / 目录建不出）与抽帧失败是同一件
/// 事——「这文件给不出封面」。回填这条 best-effort 产线传 `diagnosticOnly: true`，
/// 让**两段**都不计入用户可见错误计数、不落盘，只转入日志页的诊断/取证分节；否则
/// 保持既有错误级上报。只降级严重性，不吞证据。
void _logEmbeddedCoverFailure(
  Object error,
  StackTrace stack, {
  required bool diagnosticOnly,
}) {
  if (diagnosticOnly) {
    engineLog.logDiagnostic('extractEmbeddedVideoCoverViaFfmpeg', error);
  } else {
    engineLog.log('extractEmbeddedVideoCoverViaFfmpeg', error, stack);
  }
}

/// 纯函数：[path] 是否是播放列表清单文件（`.m3u8`/`.m3u`，大小写不敏感）。
///
/// 清单是**文本列表**不是媒体流本体：本地清单喂 ffmpeg 抽帧必然
/// `Invalid data found when processing input`。判定只看扩展名（与导入/扫描分类
/// 同一判据，真相源 [kPlaylistManifestExtensions]），不做 IO。
bool isPlaylistManifestPath(String path) =>
    kPlaylistManifestExtensions.contains(p.extension(path).toLowerCase());

/// 纯函数：[videoPath] 是否是「本地可抽帧媒体文件」——封面**回填**队列的候选判据
/// （BUG-1564）。false 的三类各有正当去处，都不该进 ffmpeg 抽帧队列：
/// - 空路径：无源可抽；
/// - `http(s)://` 流 URL：回填不碰网络（流媒体封面走导入期缩略图下载 / host 元数据
///   产线；注意 ffmpeg 本身**能**吃远端流，导入期 `streamImportCoverStrategy` 仍走
///   [extractVideoCover]，本谓词只服务回填候选过滤，不是 ffmpeg 能力判定）；
/// - 本地播放列表清单（[isPlaylistManifestPath]）：文本清单不是媒体流本体，
///   抽帧永远失败——嵌套 m3u8 条目拆集成的行 `videoPath` 就是 `.m3u8` 自身。
/// - 其它网络流协议（rtsp / rtmp / udp …，IPTV 频道）：同 http(s)，且直播流
///   ffmpeg 抽帧会一直等到超时；
/// - `.strm` 流指针（[isStrmPath]）：文本文件，真正的流在起播时才读出来。
///
/// 网络流与 `.strm` 两类统一走 [lacksLocalMediaFile]（与哈希识别、互联下发、同步
/// 上传同一判据）。
bool isLocalFrameExtractableVideoSource(String videoPath) {
  final String path = videoPath.trim();
  if (path.isEmpty) return false;
  if (lacksLocalMediaFile(path)) return false;
  if (isPlaylistManifestPath(path)) return false;
  return true;
}

/// [isLocalFrameExtractableVideoSource] 的库内形态版：[path] 是 `video_books.video_path`
/// 读出的值。「是不是本地媒体文件」只看值本身——URI 形态按流判，逻辑路径按它的文件名判清单 /
/// `.strm` / DVD 标题——不看本宿主此刻能否解析：解析不了的本地文件（盘没挂、宿主没有该根）
/// 仍是本地文件，之后按「文件不在」处理，不能被当成「没有本地帧可抽」静默放过（BUG-5788）。
bool isLocalFrameExtractableStoredVideo(StoredPath? path) => switch (path) {
  null => false,
  UriPath(:final String uri) => isLocalFrameExtractableVideoSource(uri),
  _ => isLocalFrameExtractableVideoSource(storedPathNamingText(path)),
};

/// 封面回填候选判据默认探测的头部字节数（[hasHollowMediaHeader]）。
const int kHollowMediaHeaderProbeBytes = 64 * 1024;

/// 纯函数：[head]（文件**头部**若干字节）是否说明「内容尚未落盘」——空，或全为 `0x00`。
///
/// BUG-1867：判据的正当性在于**每种被支持的容器头部都有魔数**——MPEG-TS 的 `0x47`
/// sync 字节（`.m2ts` 是 192 字节步长、前 4 字节 TP_extra_header）、MP4/MOV 的 `ftyp`、
/// Matroska 的 `1A 45 DF A3`、AVI/WAV 的 `RIFF`、FLV 的 `FLV`。合法媒体文件的头部
/// **不可能**全零，所以「全零 = 还不是媒体」没有误伤面。
bool isHollowMediaHeaderBytes(List<int> head) {
  if (head.isEmpty) return true;
  for (final int byte in head) {
    if (byte != 0) return false;
  }
  return true;
}

/// [path] 的头 [kHollowMediaHeaderProbeBytes] 字节是否「尚未落盘」
/// （见 [isHollowMediaHeaderBytes]）。
///
/// BUG-1867 根因②：torrent **预分配但未下载完成**的文件在文件系统层与真视频完全
/// 一致——正确的扩展名、正确的字节数（甚至 8GB）、路径存在，`existsSync()` 与
/// [isLocalFrameExtractableVideoSource] 两道判据都放行，只有**内容**还是空洞。喂给
/// ffmpeg 的结果恒是 `Error opening input files: Invalid data found when processing
/// input`。
///
/// 这条判据买的**不是**时间：ffmpeg 在头部就 probe 失败，实测 0.02s/条（本机 12 条
/// 空洞 BDMV 合计 0.3s），一次 64KB 读只把它压到 1.3ms。买的是「还没下完」这件事
/// 被判成**确定性的 null**，而不是靠 ffmpeg 的错误文本去反推；判定也因此不依赖
/// ffmpeg 的具体行为（构建裁掉某个 demuxer 或换版本都不影响它的正确性）。
///
/// **读不出来 ≠ 空壳。** 打开/读取失败（权限、盘掉线、竞态删除、传进来的根本不是
/// 普通文件）一律返回 `false`，并记一条诊断。把读失败算成空壳会让所有调用方静默拿到
/// null——一条日志都没有，用户主动触发的导入/换封面也查不出「为什么没有封面」。返回
/// false 是把这类输入交回给下游 ffmpeg，让它按原本那条**可诊断**路径失败
/// （严重性由各调用方的 `diagnosticOnly` 决定）。
///
/// 全程 async（`open` / `length` / `read`）：书架封面回填在 UI isolate 上逐行调
/// [extractVideoCover]，同步读盘会在 NAS 休眠 / 网络盘慢时每条待回填的行卡一次
/// 界面（与 BUG-3756 清掉的那批同步 IO 同类）。
Future<bool> hasHollowMediaHeader(String path) async {
  RandomAccessFile? handle;
  try {
    handle = await File(path).open();
    final int length = await handle.length();
    if (length <= 0) return true;
    final int wanted = length < kHollowMediaHeaderProbeBytes
        ? length
        : kHollowMediaHeaderProbeBytes;
    return isHollowMediaHeaderBytes(await handle.read(wanted));
  } catch (e) {
    engineLog.logDiagnostic('hasHollowMediaHeader', '$path: $e');
    return false;
  } finally {
    try {
      await handle?.close();
    } catch (_) {}
  }
}

/// 由 [bookUid] 生成视频封面文件名（无目录），把路径分隔符与 `:` 等非法字符
/// 归一成 `_`，避免 `video/playlist/...` 这类带 `/` `:` 的 bookUid 当文件名非法
/// （尤其 Windows）。纯函数，便于单测。
///
/// TODO-817 M1c 曾从 `video_import_dialog.dart`（UI 层）下沉到
/// `desktop_audio_clipper.dart`；审计 §1-A 再迁到本文件（封面命名的自然归宿）。
/// `video_import_dialog.dart` 仍 re-export 本符号，既有调用点零改动。
String videoCoverFileName(String bookUid) {
  final String safe = safeWindowsFileName(bookUid);
  return '$safe.jpg';
}

/// TODO-1281：把**远端封面 URL**（YouTube 缩略图 `youtubeThumbnailUrl` 等）下载到
/// [outputPath]（调用方用 [videoCoverFileName] + [AppPaths.videoCoversDirectory] 拼出
/// 与 [extractVideoCover] 同目录同命名，书架显示逻辑复用），成功返回 [outputPath]，否则
/// 返回 null（下载失败 / 非 2xx / 空体 / 非图片 / 非法 URL）——**best-effort**，绝不抛：
/// 导入仍成功，书架显示占位。流媒体书 videoPath 是 URL、ffmpeg 抽帧不适用，故封面走
/// 缩略图 URL 下载。
///
/// **落盘走统一收口 [MediaCoverService.applyCoverBytes]**（原子 `.tmp`+rename、失败
/// 不动旧封面、成功后双键驱逐解码缓存），响应体先过 [looksLikeImageBytes] 魔数/
/// Content-Type 校验。本函数虽然住在「导入期首写产线」文件里，实际是被**三个覆盖写
/// 场景**复用的通用下载器（番剧下载重放 `reuseExistingPaths` 覆盖同名文件、流媒体
/// 换封面、导入弹窗重取缩略图）；旧实现的裸 `writeAsBytes` 继承了首写豁免却跑在覆盖
/// 路径上，同路径重下后 UI 命中旧解码缓存 = 显示旧图，正是 BUG-1118 的形状。
///
/// [timeout] 是整次下载（连接 + 响应体）的总预算，到点中止底层传输并按失败返回：
/// 响应头到了、正文却停住的链路没有别的东西会叫停它。
///
/// [httpClient] 仅供测试注入（默认自建、用完关闭）；把「下载 IO」与「目录解析」分离，让
/// 本函数无需 path_provider 即可单测（调用方负责解析 [outputPath]）。
Future<String?> downloadVideoCoverToPath({
  required String coverUrl,
  required String outputPath,
  http.Client? httpClient,
  Duration timeout = kCoverImageDownloadTimeout,
}) {
  final VideoScrapeOperationLease? lease =
      VideoScrapeOperationGate.tryEnterOperation();
  if (lease == null) return Future<String?>.value();
  return _downloadVideoCoverToPathUnlocked(
    coverUrl: coverUrl,
    outputPath: outputPath,
    httpClient: httpClient,
    timeout: timeout,
  ).whenComplete(lease.release);
}

Future<String?> _downloadVideoCoverToPathUnlocked({
  required String coverUrl,
  required String outputPath,
  required http.Client? httpClient,
  required Duration timeout,
}) async {
  final Uri? uri = Uri.tryParse(coverUrl);
  if (uri == null || !uri.hasScheme) return null;
  final http.Client client = httpClient ?? createAppHttpIoClient();
  final CoverDownloadDeadline deadline = CoverDownloadDeadline(timeout);
  try {
    final http.Response res = await fetchCoverImageResponse(
      client,
      uri,
      deadline: deadline,
    );
    if (res.statusCode < 200 || res.statusCode >= 300) return null;
    if (res.bodyBytes.isEmpty) return null;
    // 非图片（错误页 HTML / 占位文本）不落盘：零字节封面与「一张 404 页面」在书架
    // 上同样是坏图，但后者还会顶掉本来能抽出来的帧。
    if (!looksLikeImageBytes(res.bodyBytes, res.headers['content-type'])) {
      return null;
    }
    await File(outputPath).parent.create(recursive: true);
    await writeCoverBytesAtomically(bytes: res.bodyBytes, destPath: outputPath);
    return outputPath;
  } catch (_) {
    return null;
  } finally {
    deadline.dispose();
    if (httpClient == null) client.close();
  }
}

/// 提取 [videoPath] 的书架封面存进 app 文档目录的
/// `video_covers/<sanitized bookUid>.jpg`（持久路径，非 temp），返回封面绝对
/// 路径；ffmpeg 缺失（移动端）/失败时返回 null（导入仍成功，书架显示占位）。
///
/// 优先级：**① 视频自带封面**（mkv 的 `cover.*` 附件 / mp4 的 attached_pic 海报，
/// 见 [extractEmbeddedVideoCoverViaFfmpeg]）；自带封面通常是制作方/刮削器精挑的
/// 海报，比随机帧更具代表性。**② 无自带封面再退回抽帧**（[atSeconds] 处一帧，
/// 默认 10s 起，抽到黑场帧再往后换时刻，见 [grabFirstNonBlackCoverFrame]）。两路输出
/// 同一 outputPath，书架显示逻辑不变。
Future<String?> extractVideoCover({
  required String videoPath,
  required String bookUid,
  double atSeconds = 10.0,
  // BUG-891：远端自签主机的 TLS 证书 SHA-256 钉扎指纹（透传给抽帧 ffmpeg），非远端/公网源为 null。
  String? tlsPinSha256,
  // BUG-1867：best-effort 后台产线（书架封面回填）把抽帧失败降级成诊断日志，见
  // [extractVideoFrameViaFfmpeg]。用户主动触发的导入/换封面路径保持默认 false。
  bool diagnosticOnly = false,
}) {
  final VideoScrapeOperationLease? lease =
      VideoScrapeOperationGate.tryEnterOperation();
  if (lease == null) return Future<String?>.value();
  return _extractVideoCoverUnlocked(
    videoPath: videoPath,
    bookUid: bookUid,
    atSeconds: atSeconds,
    tlsPinSha256: tlsPinSha256,
    diagnosticOnly: diagnosticOnly,
  ).whenComplete(lease.release);
}

Future<String?> _extractVideoCoverUnlocked({
  required String videoPath,
  required String bookUid,
  required double atSeconds,
  required String? tlsPinSha256,
  required bool diagnosticOnly,
}) async {
  // 蓝光标题（`BDMV/PLAYLIST/*.mpls`）不是码流，另走 [_extractBlurayTitleCover]。
  if (isBlurayPlaylistPath(videoPath)) {
    return _extractBlurayTitleCover(
      videoPath: videoPath,
      bookUid: bookUid,
      atSeconds: atSeconds,
      diagnosticOnly: diagnosticOnly,
    );
  }
  // BUG-1564：**本地**播放列表清单（.m3u8/.m3u）是文本列表不是媒体流，两条 ffmpeg
  // 路（内嵌封面 / 抽帧）对它都必然失败（`Invalid data found`）——在抽取器层直接
  // 拒收，所有调用方（回填 / 拆集导入遍历嵌套清单条目 / 外部打开 / host 服务）一并
  // 免疫，不再各自烧一次 ffmpeg 子进程。远端 `http(s)://…m3u8` 是 HLS 流、ffmpeg
  // 能直接抽（流媒体导入的 ffmpegFrame 策略依赖这条路），不在拒收之列。
  final bool isRemoteInput =
      videoPath.startsWith('http://') || videoPath.startsWith('https://');
  if (!isRemoteInput && isPlaylistManifestPath(videoPath)) return null;
  // BUG-1867：**本地**文件的内容尚未落盘（头部全零 —— torrent 预分配的空洞文件）时，
  // 两条 ffmpeg 路对它同样必然失败（`Invalid data found`）。与上面的清单拒收同层收口：
  // 所有调用方（回填 / 导入 / 拆集 / host 服务）一并免疫，给出确定性的 null 而不是靠
  // ffmpeg 的行为兜底。远端输入不做本判据（读不到本地字节，且 ffmpeg 能直接吃流）。
  //
  // 这里是这条判据的**唯一**一道门：调用方（含书架回填）不再各自预判一次，否则同一
  // 事实两处真相源，且两处会各读一次 64KB。
  if (!isRemoteInput && await hasHollowMediaHeader(videoPath)) return null;
  // TODO-1236：经 AppPaths 解析封面目录（跟随桌面自定义数据根 →
  // `<dataRoot>/documents/video_covers`；默认根仍是平台 Documents），与 TODO-1226
  // 迁移白名单 `video_covers` 一致，避免自定义数据根下新封面落回平台 Documents。
  final Directory coverDir = await enginePaths.videoCoversDirectory();
  final String outputPath = p.join(coverDir.path, videoCoverFileName(bookUid));
  // ① 优先视频自带封面（attached_pic）。
  final String? embedded = await extractEmbeddedVideoCoverViaFfmpeg(
    inputPath: videoPath,
    outputPath: outputPath,
    diagnosticOnly: diagnosticOnly,
  );
  if (embedded != null) return embedded;
  // 纯音频没有画面可抽：抽帧必败，改用同目录的专辑封面（`cover.jpg` /
  // `folder.jpg` / `poster.jpg`，与视频 sidecar 海报同一套命名）。
  if (isAudioOnlyMediaPath(videoPath)) {
    if (isRemoteInput) return null;
    return copyFolderCoverForAudio(
      audioPath: videoPath,
      outputPath: outputPath,
    );
  }
  // ② 无自带封面：退回抽帧。BUG-3044：固定时刻常落在片头 logo 淡出 / 场间黑场，
  // 按候选时刻依次抽，取第一张非黑帧。
  return grabFirstNonBlackCoverFrame(
    outputPath: outputPath,
    candidateSeconds: coverFrameCandidateSeconds(atSeconds),
    diagnosticOnly: diagnosticOnly,
    grab:
        ({
          required String outputPath,
          required double atSeconds,
          required bool diagnosticOnly,
        }) => extractVideoFrameViaFfmpeg(
          inputPath: videoPath,
          outputPath: outputPath,
          atSeconds: atSeconds,
          tlsPinSha256: tlsPinSha256,
          diagnosticOnly: diagnosticOnly,
        ),
  );
}

/// 蓝光标题的 `videoPath` 是 `BDMV/PLAYLIST/*.mpls`（或分集的虚拟路径
/// `00001.p03.mpls`）——「描述怎么播」的文件，不是码流。它不带内嵌封面、也没有
/// 「头部全零」可判，直接按这条标题自己的时间轴抽帧：ffmpeg 后端
/// （`BlurayFfmpegBackend`）把它改写成只含这条标题各段的 concat 清单，加密段经
/// AACS 会话解密，与制卡抽取同一条输入链。
///
/// BUG-5312：原来换成第一段 `STREAM/*.m2ts` 直接交给 ffmpeg——加密盘的 m2ts 是密文
/// （`could not find sync byte`），各集一律没有封面；第一集的第一段还是几秒的厂标，
/// 10 秒处根本没有画面。
///
/// 空洞拒收（[hasHollowMediaHeader]）不适用：路径指向的是清单而不是码流。
Future<String?> _extractBlurayTitleCover({
  required String videoPath,
  required String bookUid,
  required double atSeconds,
  required bool diagnosticOnly,
}) async {
  if (await readBlurayMemberPlaylist(videoPath) == null) return null;
  final Directory coverDir = await enginePaths.videoCoversDirectory();
  return grabFirstNonBlackCoverFrame(
    outputPath: p.join(coverDir.path, videoCoverFileName(bookUid)),
    candidateSeconds: coverFrameCandidateSeconds(atSeconds),
    diagnosticOnly: diagnosticOnly,
    grab:
        ({
          required String outputPath,
          required double atSeconds,
          required bool diagnosticOnly,
        }) => extractVideoFrameViaFfmpeg(
          inputPath: videoPath,
          outputPath: outputPath,
          atSeconds: atSeconds,
          diagnosticOnly: diagnosticOnly,
        ),
  );
}

/// BUG-3044：判「近全黑帧」的平均亮度上限（0–255）。保守：只拦真正的黑场 / 淡出
/// 末段，暗场戏（夜景、室内）的均值通常远高于它。
const double kNearlyBlackMeanLuma = 16;

/// BUG-3044：判「近全黑帧」的亮度标准差上限。黑底上有一块亮 logo / 字幕的帧标准差
/// 很大，不算黑帧（它至少有可辨认的内容）。
const double kNearlyBlackLumaStdDev = 10;

/// 纯函数：[bytes]（一张编码后的图片）是否是近全黑帧——平均亮度 <
/// [kNearlyBlackMeanLuma] **且**亮度标准差 < [kNearlyBlackLumaStdDev]。
///
/// 解码后先缩到 64px 宽（均值插值）再统计，1080p 帧也只算几千个像素。解码不出的
/// 字节返回 false：这里只回答「是不是黑」，坏图由发布时的完整性校验拦。
bool isNearlyBlackFrame(Uint8List bytes) {
  if (bytes.isEmpty) return false;
  final FushiComputeImage kernel = FushiComputeImage.instance;
  // 原生解码，按 EXIF 方向转正；解不出返回 null，完整性由 [publishStagedCoverFile] 判。
  final FfcDecodedImage? decoded = kernel.decode(bytes);
  if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
    return false;
  }
  final Uint8List pixels;
  final int sampleWidth;
  final int sampleHeight;
  if (decoded.width > 64) {
    // 高按转正后的宽高比四舍五入；缩成 0 行就没有可统计的像素。
    final int height = (64 * (decoded.height / decoded.width)).round();
    if (height <= 0) return false;
    sampleWidth = 64;
    sampleHeight = height;
    pixels = kernel.resize(
      decoded.pixels,
      stride: decoded.width * decoded.channels,
      channels: decoded.channels,
      cropWidth: decoded.width,
      cropHeight: decoded.height,
      dstWidth: 64,
      dstHeight: height,
      interpolation: FfcInterpolation.average,
    );
  } else {
    sampleWidth = decoded.width;
    sampleHeight = decoded.height;
    pixels = decoded.pixels;
  }
  final int channels = decoded.channels;
  final int count = sampleWidth * sampleHeight;
  if (count == 0) return false;
  double sum = 0;
  double sumSquares = 0;
  final int totalBytes = count * channels;
  for (int i = 0; i < totalBytes; i += channels) {
    final double luma =
        0.299 * pixels[i] + 0.587 * pixels[i + 1] + 0.114 * pixels[i + 2];
    sum += luma;
    sumSquares += luma * luma;
  }
  final double mean = sum / count;
  final double variance = sumSquares / count - mean * mean;
  final double stdDev = variance <= 0 ? 0 : math.sqrt(variance);
  return mean < kNearlyBlackMeanLuma && stdDev < kNearlyBlackLumaStdDev;
}

/// BUG-3044：[atSeconds] 抽到黑帧后依次再试的更晚时刻（秒）。只取严格晚于
/// [atSeconds] 的项；总候选数因此有界（≤ 1 + 本表长度）。
const List<double> kCoverFrameFallbackSeconds = <double>[30, 90, 240];

/// 纯函数：封面抽帧的候选时刻序列——先 [atSeconds]，再 [kCoverFrameFallbackSeconds]
/// 里更晚的时刻（升序）。
List<double> coverFrameCandidateSeconds(double atSeconds) => <double>[
  atSeconds,
  ...kCoverFrameFallbackSeconds.where((double s) => s > atSeconds),
];

/// 单帧抓取函数：把 [atSeconds] 处的一帧写到 [outputPath]，成功返回 [outputPath]、
/// 拿不到帧（seek 越界 / ffmpeg 失败）返回 null，绝不抛。生产实现是
/// [extractVideoFrameViaFfmpeg]；测试注入替身。
typedef CoverFrameGrabber =
    Future<String?> Function({
      required String outputPath,
      required double atSeconds,
      required bool diagnosticOnly,
    });

/// 黑帧判定函数（生产实现在后台 isolate 跑 [isNearlyBlackFrame]）。
typedef CoverBlackFrameDetector = Future<bool> Function(Uint8List bytes);

Future<bool> _isNearlyBlackFrameOffThread(Uint8List bytes) =>
    runIsolateWithRoots(() => isNearlyBlackFrame(bytes));

/// BUG-3044：按 [candidateSeconds] 依次抽帧，把**第一张非黑帧**发布为 [outputPath]。
///
/// - 每个候选先抽到独立的 staged 路径（[stagedCoverPath]），判过黑帧才经
///   [publishStagedCoverFile] 原子发布——中间的黑帧**从不**落到 [outputPath]，已有的
///   好封面不会被它覆盖；
/// - 某个候选拿不到帧（seek 越过片尾 / 失败）就停，不再试更晚的时刻；
/// - 全部候选都是黑帧：发布**第一张**（有封面总比占位好，且与旧行为一致）；
/// - 第一个候选沿用调用方的 [diagnosticOnly]（它就是旧行为里那一次抽帧）；之后的
///   候选是机会性的补救，失败一律只记诊断，不进用户可见错误计数。
///
/// 未被选中的候选在返回前删除。从不抛：读候选 / 发布失败返回 null。
@visibleForTesting
Future<String?> grabFirstNonBlackCoverFrame({
  required String outputPath,
  required List<double> candidateSeconds,
  required bool diagnosticOnly,
  required CoverFrameGrabber grab,
  CoverBlackFrameDetector isBlack = _isNearlyBlackFrameOffThread,
}) async {
  final List<File> produced = <File>[];
  File? firstBlack;
  try {
    for (int i = 0; i < candidateSeconds.length; i++) {
      final String? grabbed = await grab(
        outputPath: stagedCoverPath(outputPath),
        atSeconds: candidateSeconds[i],
        diagnosticOnly: i == 0 ? diagnosticOnly : true,
      );
      if (grabbed == null) break;
      final File candidate = File(grabbed);
      produced.add(candidate);
      if (!await isBlack(await candidate.readAsBytes())) {
        await publishStagedCoverFile(staged: candidate, destPath: outputPath);
        return outputPath;
      }
      firstBlack ??= candidate;
    }
    if (firstBlack == null) return null;
    await publishStagedCoverFile(staged: firstBlack, destPath: outputPath);
    return outputPath;
  } on CoverImageInvalidException catch (e, stack) {
    _logCoverFrameFailure(e, stack, diagnosticOnly: diagnosticOnly);
    return null;
  } on FileSystemException catch (e, stack) {
    _logCoverFrameFailure(e, stack, diagnosticOnly: diagnosticOnly);
    return null;
  } finally {
    // 已发布的候选已被改名到 outputPath，这里只清掉没被选中的。
    for (final File file in produced) {
      try {
        if (file.existsSync()) file.deleteSync();
      } catch (_) {}
    }
  }
}

void _logCoverFrameFailure(
  Object error,
  StackTrace stack, {
  required bool diagnosticOnly,
}) {
  if (diagnosticOnly) {
    engineLog.logDiagnostic('grabFirstNonBlackCoverFrame', error);
  } else {
    engineLog.log('grabFirstNonBlackCoverFrame', error, stack);
  }
}

/// 纯音频（专辑曲目）的封面兜底：把 [audioPath] 同目录的 sidecar 海报
/// （[SidecarScanner] 的 `poster` > `folder` > `cover` 命名）拷成 [outputPath]。
///
/// 返回 [outputPath]；目录里没有海报、或海报不是完整可解码的图片时返回 null
/// （导入照常成功，书架显示占位）。从不抛。
@visibleForTesting
Future<String?> copyFolderCoverForAudio({
  required String audioPath,
  required String outputPath,
}) async {
  final File? poster = (await SidecarScanner.scan(audioPath)).posterFile;
  if (poster == null) return null;
  try {
    await File(outputPath).parent.create(recursive: true);
    await copyCoverFileAtomically(source: poster, destPath: outputPath);
    return outputPath;
  } on Object catch (e) {
    engineLog.logDiagnostic(
      'VideoCover',
      'folder cover ${poster.path} unusable for $audioPath: $e',
    );
    return null;
  }
}

/// 视频封面抽取器签名（[extractVideoCover] 的形状）。仅供 [extractPlaylistCover]
/// 注入测试替身，生产路径默认走 [extractVideoCover]。
typedef VideoCoverExtractor =
    Future<String?> Function({
      required String videoPath,
      required String bookUid,
      double atSeconds,
    });

/// 播放列表封面：依次尝试 [episodePaths] 里的各集，返回**首个成功**抽到封面的绝对
/// 路径；全部失败（首集缺失 / 远端占位 / 无可抽帧）返回 null。
///
/// TODO-1237 ①「m3u8 播放列表导入少封面」根因：旧路径只对 `entries.first.path` 调一次
/// [extractVideoCover]，首集一旦不可用（文件缺失、OP/预告短片、远端 URL 占位、m3u8
/// 相对路径没解析到真文件）就整张播放列表卡在书架占位图；而单视频天然只有一个候选、
/// 有 ffmpeg 就有封面。这里遍历到**首个可用集**拿到有代表性的封面，与单视频对齐。单集
/// 播放列表退化为一次 [extractVideoCover] 调用，行为不变。
///
/// [maxAttempts] 限制最多尝试的集数（默认 5），避免整列都不可用（尤其远端每集 ffmpeg
/// 30s 超时）时把导入拖成分钟级。空路径跳过且不计入尝试次数。[extractor] 仅供测试注入。
Future<String?> extractPlaylistCover({
  required List<String> episodePaths,
  required String bookUid,
  double atSeconds = 10.0,
  int maxAttempts = 5,
  @visibleForTesting VideoCoverExtractor? extractor,
}) async {
  final VideoCoverExtractor extract = extractor ?? extractVideoCover;
  int attempts = 0;
  for (final String path in episodePaths) {
    if (path.isEmpty) continue;
    if (attempts >= maxAttempts) break;
    attempts++;
    final String? cover = await extract(
      videoPath: path,
      bookUid: bookUid,
      atSeconds: atSeconds,
    );
    if (cover != null) return cover;
  }
  return null;
}
