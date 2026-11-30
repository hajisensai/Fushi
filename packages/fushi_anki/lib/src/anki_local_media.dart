import 'dart:io';
import 'dart:math' show Random;

import 'anki_models.dart';
import 'anki_remote_media_http.dart';
import 'anki_media_naming.dart';

/// 单词音频引用落成本地文件的结果：[file] 为 null 时 [failureReason] 说明原因
/// （都为 null = 这张卡没有单词音频）。文件名按内容哈希（`fushi_audio_<sha>.ext`），
/// 同名即同内容。
class AnkiLocalAudio {
  const AnkiLocalAudio.none() : file = null, failureReason = null;
  const AnkiLocalAudio.file(File this.file) : failureReason = null;
  const AnkiLocalAudio.failed(String this.failureReason) : file = null;

  final File? file;
  final String? failureReason;
}

/// 把 `fields['audio']`（`data:` URI / 本地路径 / 公网 URL）落成一个本地文件。
///
/// 不上传到任何 Anki：只负责「拿到字节、按内容命名、写进缓存目录」。本地文件原样
/// 返回，不复制。公网下载经应用代理出口（BUG-1498），非 200 不落盘（HBK-AUDIT-019）。
/// 失败文案由调用方的 `BaseAnkiRepository.audioFetch*Reason` 给，全仓只有那一份。
Future<AnkiLocalAudio> materializeAnkiWordAudio(
  String ref, {
  required String Function(int statusCode, String url) httpFailureReason,
  required String Function(Object error, String url) errorReason,
  Directory? cacheDir,
}) async {
  try {
    switch (AnkiAudioRef.classify(ref)) {
      case AnkiAudioRefKind.empty:
        return const AnkiLocalAudio.none();
      case AnkiAudioRefKind.dataUri:
        final data = AnkiAudioRef.decodeDataUri(ref);
        if (data == null) return const AnkiLocalAudio.none();
        return AnkiLocalAudio.file(
          await _writeHashed(
            data.bytes,
            sourceName: 'word_audio.${data.extension}',
            fallbackExtension: data.extension,
            cacheDir: cacheDir,
          ),
        );
      case AnkiAudioRefKind.localFile:
        final File file = File(AnkiAudioRef.localPath(ref));
        return file.existsSync()
            ? AnkiLocalAudio.file(file)
            : const AnkiLocalAudio.none();
      case AnkiAudioRefKind.remoteUrl:
        final HttpClient client = createAnkiRemoteMediaHttpClient();
        try {
          final HttpClientRequest request = await client.getUrl(Uri.parse(ref));
          final HttpClientResponse response = await request.close();
          if (response.statusCode != 200) {
            await response.drain<void>();
            return AnkiLocalAudio.failed(
              httpFailureReason(response.statusCode, ref),
            );
          }
          final List<int> bytes = await response.fold<List<int>>(
            <int>[],
            (List<int> a, List<int> b) => a..addAll(b),
          );
          return AnkiLocalAudio.file(
            await _writeHashed(
              bytes,
              sourceName: ref,
              fallbackExtension: ankiAudioExtensionFor(
                response.headers.contentType,
                ref,
              ),
              cacheDir: cacheDir,
            ),
          );
        } finally {
          client.close();
        }
    }
  } catch (e) {
    return AnkiLocalAudio.failed(errorReason(e, ref));
  }
}

/// 下载音频的扩展名：先看 Content-Type，再看 URL 路径，最后退回 mp3。
String ankiAudioExtensionFor(ContentType? contentType, String url) {
  switch (contentType?.mimeType) {
    case 'audio/mpeg':
      return 'mp3';
    case 'audio/aac':
      return 'aac';
    case 'audio/mp4':
    case 'audio/x-m4a':
      return 'm4a';
    case 'audio/wav':
    case 'audio/x-wav':
      return 'wav';
    case 'audio/ogg':
    case 'audio/opus':
      return 'ogg';
    case 'audio/webm':
      return 'webm';
    case 'audio/flac':
    case 'audio/x-flac':
      return 'flac';
  }
  final String path = Uri.tryParse(url)?.path ?? url;
  final int lastDot = path.lastIndexOf('.');
  final int lastSlash = path.lastIndexOf('/');
  if (lastDot > lastSlash && lastDot < path.length - 1) {
    return path.substring(lastDot + 1).toLowerCase();
  }
  return 'mp3';
}

Future<File> _writeHashed(
  List<int> bytes, {
  required String sourceName,
  required String fallbackExtension,
  Directory? cacheDir,
}) async {
  final String name = await fushiAnkiMediaFilenameForBytesAsync(
    prefix: 'fushi_audio_',
    bytes: bytes,
    sourceName: sourceName,
    fallbackExtension: fallbackExtension,
  );
  return writeAnkiMediaStagingFile(name, bytes: bytes, dir: cacheDir);
}

/// Anki 媒体暂存目录（[ankiDictionaryMediaCacheDirPath]）的**唯一写入口**：把 [bytes]
/// 或 [copyFrom] 的内容落成 [dir]（默认就是暂存目录）里名为 [name] 的文件，返回落好的
/// 文件。
///
/// 这个目录是多写者共享的：一次制卡里单词音频与句子音频可能是同一个文件，按内容哈希得到
/// 同一个名字、并发落盘；app 与 fushi_server 两个宿主、多个进程也写同一个固定目录；读方
/// （AnkiDroid 经 FileProvider、AnkiConnect 上传、AnkiMobile）随时可能在读。所以先写到同
/// 目录下本次调用独有的临时名，再一次原子改名到位：读方只会看到完整文件，同名并发写互不
/// 踩（名字由内容 / 词典条目派生，同名即同内容，后到的覆盖等价）。原地 `copy` /
/// `writeAsBytes` 会被并发写截断；Windows 上 `copy` 撞到已存在的目标还会直接失败。
Future<File> writeAnkiMediaStagingFile(
  String name, {
  List<int>? bytes,
  File? copyFrom,
  Directory? dir,
}) async {
  if ((bytes == null) == (copyFrom == null)) {
    throw ArgumentError('exactly one of bytes / copyFrom must be given');
  }
  if (name.isEmpty ||
      name.contains('/') ||
      name.contains(r'\') ||
      name == '.' ||
      name == '..') {
    throw ArgumentError.value(name, 'name', 'must be a plain file name');
  }
  final Directory target = dir ?? Directory(ankiDictionaryMediaCacheDirPath());
  await target.create(recursive: true);
  final String sep = Platform.pathSeparator;
  final File part = File(
    '${target.path}$sep.$name.${pid}_'
    '${_stagingRandom.nextInt(1 << 32).toRadixString(36)}.part',
  );
  try {
    if (copyFrom != null) {
      await copyFrom.copy(part.path);
    } else {
      await part.writeAsBytes(bytes!, flush: true);
    }
    return await part.rename('${target.path}$sep$name');
  } catch (_) {
    // 原错误照常抛出；这里只收拾本次调用自己的临时名，收拾不掉不该盖住原错误。
    if (await part.exists()) {
      await part.delete().then((_) {}, onError: (Object _) {});
    }
    rethrow;
  }
}

final Random _stagingRandom = Random();
