import 'dart:async';
import 'dart:io';
import 'dart:math' show Random;

import 'package:fushi_core/fushi_core.dart' show ContractError;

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
  } on Exception catch (e) {
    return AnkiLocalAudio.failed(errorReason(e, ref));
  }
}

/// 下载远端单词音频并写入 Anki 媒体暂存目录（`fushi_audio_<sha>.<ext>`）。
///
/// 走应用代理出口（BUG-1498），非 200 不落盘（HBK-AUDIT-019），按响应 Content-Type /
/// URL 路径解析真实扩展名（HBK-AUDIT-062），sha256 卸到后台 isolate（BUG-933）。
Future<({File? file, String? httpFailureReason})>
downloadRemoteAudioToStagingFile(
  String url, {
  required String Function(int statusCode, String url) httpFailureReason,
}) async {
  final HttpClient client = createAnkiRemoteMediaHttpClient();
  try {
    final HttpClientRequest request = await client.getUrl(Uri.parse(url));
    final HttpClientResponse response = await request.close();
    if (response.statusCode != 200) {
      await response.drain<void>();
      return (
        file: null,
        httpFailureReason: httpFailureReason(response.statusCode, url),
      );
    }
    final List<int> bytes = await response.fold<List<int>>(
      <int>[],
      (List<int> a, List<int> b) => a..addAll(b),
    );
    final File staged = await _writeHashed(
      bytes,
      sourceName: url,
      fallbackExtension: ankiAudioExtensionFor(
        response.headers.contentType,
        url,
      ),
    );
    return (file: staged, httpFailureReason: null);
  } finally {
    client.close();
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

/// Anki 媒体暂存目录（[ankiDictionaryMediaCacheDirPath]）的**唯一写入口**：保证 [dir]
/// （默认就是暂存目录）里名为 [name] 的文件内容恰好是 [bytes] 或 [copyFrom] 的内容，返回
/// 这个文件。
///
/// 这个目录是多写者共享的：一次制卡里单词音频与句子音频可能是同一个文件，按内容哈希得到
/// 同一个名字、并发落盘；app 与 fushi_server 两个宿主、多个进程也写同一个固定目录；读方
/// （AnkiDroid 经 FileProvider、AnkiConnect 上传、AnkiMobile）随时可能在读。所以：
///
/// * 目标已经是这份内容就不再写（名字多由内容派生，同名同内容是常态）：不去替换一个
///   读方可能正打开着的文件。Windows 上替换一个正被打开 / 正被另一次改名替换的目标，
///   `MoveFileEx` 直接报 ACCESS_DENIED。
/// * 要写时先写到同目录下本次调用独有的临时名，再一次原子改名到位：读方只会看到完整
///   文件；内容不同的同名写照旧原子替换（后到的赢）。原地 `copy` / `writeAsBytes` 会被
///   并发写截断；Windows 上 `copy` 撞到已存在的目标还会直接失败。
/// * 本 isolate 里同一目标的写按调用顺序串行：后到的先看到前一次落好的结果，同内容就
///   不再写，不会两次改名撞在同一个目标上。
/// * 别的进程 / isolate 同时改名到同一目标而本次改名失败时，目标若已是这份内容，要的
///   结果已经成立，按落好返回；否则原错误照常抛出。
Future<File> writeAnkiMediaStagingFile(
  String name, {
  List<int>? bytes,
  File? copyFrom,
  Directory? dir,
}) async {
  if ((bytes == null) == (copyFrom == null)) {
    throw ContractError('exactly one of bytes / copyFrom must be given');
  }
  if (name.isEmpty ||
      name.contains('/') ||
      name.contains(r'\') ||
      name == '.' ||
      name == '..') {
    throw const FormatException('Anki media name must be a plain file name');
  }
  final Directory target = dir ?? Directory(ankiDictionaryMediaCacheDirPath());
  final File dest = File('${target.path}${Platform.pathSeparator}$name');
  return _serializedPerTarget<File>(
    _stagingTargetKey(dest),
    () =>
        _landStagingFile(target, name, dest, bytes: bytes, copyFrom: copyFrom),
  );
}

Future<File> _landStagingFile(
  Directory target,
  String name,
  File dest, {
  List<int>? bytes,
  File? copyFrom,
}) async {
  await target.create(recursive: true);
  if (await _holdsContent(dest, bytes: bytes, copyFrom: copyFrom)) return dest;
  final File part = File(
    '${target.path}${Platform.pathSeparator}.$name.${pid}_'
    '${_stagingRandom.nextInt(1 << 32).toRadixString(36)}.part',
  );
  try {
    if (copyFrom != null) {
      await copyFrom.copy(part.path);
    } else {
      await part.writeAsBytes(bytes!, flush: true);
    }
    return await part.rename(dest.path);
  } catch (error) {
    // 只收拾本次调用自己的临时名；收拾不掉不该盖住原错误。
    if (await part.exists()) {
      await part.delete().then((_) {}, onError: (Object _) {});
    }
    // 改名撞上别的写者：目标已是这份内容就是要的结果。读不了目标 = 确认不了，按原
    // 错误抛。
    if (error is FileSystemException) {
      bool landed;
      try {
        landed = await _holdsContent(dest, bytes: bytes, copyFrom: copyFrom);
      } on FileSystemException {
        landed = false;
      }
      if (landed) return dest;
    }
    rethrow;
  }
}

/// [file] 存在且内容恰好是 [bytes] / [copyFrom] 的内容。先比长度，长度不同不读内容。
Future<bool> _holdsContent(
  File file, {
  List<int>? bytes,
  File? copyFrom,
}) async {
  if (!await file.exists()) return false;
  final int length = await file.length();
  if (length != (bytes?.length ?? await copyFrom!.length())) return false;
  final List<int> want = bytes ?? await copyFrom!.readAsBytes();
  final List<int> have = await file.readAsBytes();
  for (int i = 0; i < have.length; i++) {
    if (have[i] != want[i]) return false;
  }
  return true;
}

/// 同一目标文件在本 isolate 里的写入队尾（按 [_stagingTargetKey]）。
final Map<String, Future<void>> _stagingTails = <String, Future<void>>{};

/// 同一 [key] 的 [body] 按调用顺序一个接一个跑；队列空了就把条目删掉。
Future<T> _serializedPerTarget<T>(String key, Future<T> Function() body) {
  final Future<void> previous = _stagingTails[key] ?? Future<void>.value();
  final Completer<void> done = Completer<void>();
  final Future<void> tail = done.future;
  _stagingTails[key] = tail;
  return previous.then((_) => body()).whenComplete(() {
    done.complete();
    if (identical(_stagingTails[key], tail)) _stagingTails.remove(key);
  });
}

/// 目标文件的队列键：绝对路径；Windows 的路径不分大小写，统一成小写。
String _stagingTargetKey(File dest) {
  final String path = dest.absolute.path;
  return Platform.isWindows ? path.toLowerCase() : path;
}

final Random _stagingRandom = Random();
