import 'dart:io';
import 'dart:math';

import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_cli/fushi_cli.dart' show CtlFailure;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/system_junk_entries.dart'
    show outputDraftFileName;
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/video_local_files.dart'
    show isLocalVideoFilePath, playlistEntryPaths;
import 'package:fushi_engine/utils/misc/atomic_text_file.dart'
    show replaceFileAtomically;
import 'package:path/path.dart' as p;

import 'package:fushi/src/storage/storage_entity_identity.dart';

/// 导出操作「写到调用方给的那一个文件」的唯一写法。
///
/// 两步：[resolve] 在动手之前判路径能不能写；[publish] 先写同目录的草稿，成功才换上去。
/// 同名文件与受保护文件在**换上去的那一刻**再判一次——导出可能跑几分钟到几小时，开始时查过
/// 一次不作数。
class CtlExportTarget {
  const CtlExportTarget._(
    this.path, {
    required bool overwrite,
    required List<String> sources,
    required Future<Iterable<String>> Function() libraryFiles,
  }) : _overwrite = overwrite,
       _sources = sources,
       _libraryFiles = libraryFiles;

  /// [raw] → 可写的目标：绝对、目录已在、缺 [extension] 自动补。
  ///
  /// [sources]：这次导出自己的原件（音频、字幕），写到它们上面一律拒绝，带 [overwrite] 也不行。
  /// [libraryFiles]：书库里登记着的其它文件，只在要替换已有文件时才读一次。两者都按「是不是磁盘
  /// 上同一个文件」判，不比路径字符串：不分大小写的卷、符号链接、硬链接都绕不过去。
  static Future<CtlExportTarget> resolve({
    required String raw,
    required String paramName,
    required String extension,
    required bool overwrite,
    required Iterable<String> sources,
    required Future<Iterable<String>> Function() libraryFiles,
  }) async {
    if (!p.isAbsolute(raw)) {
      throw CtlFailure.badRequest('$paramName 应为绝对路径，收到「$raw」');
    }
    String out = p.normalize(raw);
    if (p.extension(out).toLowerCase() != extension) out = '$out$extension';
    if (!await Directory(p.dirname(out)).exists()) {
      throw CtlFailure.notFound('目录不存在：${p.dirname(out)}');
    }
    final CtlExportTarget target = CtlExportTarget._(
      out,
      overwrite: overwrite,
      sources: List<String>.of(sources),
      libraryFiles: libraryFiles,
    );
    await target._check();
    return target;
  }

  final String path;
  final bool _overwrite;
  final List<String> _sources;
  final Future<Iterable<String>> Function() _libraryFiles;

  Future<void> _check() async {
    if (await _isAnyOf(_sources)) {
      throw CtlFailure.rejected('$path 是这次导出的原件，换个名字');
    }
    switch (await FileSystemEntity.type(path)) {
      case FileSystemEntityType.notFound:
        return;
      case FileSystemEntityType.file:
        if (!_overwrite) throw _occupied();
        if (await _isAnyOf(await _libraryFiles())) {
          throw CtlFailure.rejected('$path 是书库里登记着的文件，换个名字');
        }
      default:
        throw CtlFailure.badRequest('$path 不是文件');
    }
  }

  CtlFailure _occupied() =>
      CtlFailure.conflict('已有同名文件：$path；要替换就带 overwrite=true');

  Future<bool> _isAnyOf(Iterable<String> files) async {
    for (final String file in files) {
      if (file.isEmpty) continue;
      if (p.equals(file, path)) return true;
      if (await isSameExistingEntity(file, path)) return true;
    }
    return false;
  }

  /// [write] 往草稿里写（独占新建的唯一名字，与 [path] 同目录、同扩展名），成功后换成 [path]，
  /// 返回字节数。[beforeCommit] 在写完之后、换上去之前调（取消在这里抛）。
  ///
  /// 没写完就失败 / 取消只删草稿，原来的文件不动。写完之后换不上去（冒出了同名文件、目标成了
  /// 书库里的文件、磁盘拒绝改名）时草稿留着，路径写进失败信息与 `details.draft`：那可能是跑了
  /// 很久的结果。
  Future<int> publish(
    Future<void> Function(File draft) write, {
    void Function()? beforeCommit,
  }) async {
    final File draft = File(
      p.join(
        p.dirname(path),
        outputDraftFileName(
          path,
          tag: _random.nextInt(1 << 32).toRadixString(16),
        ),
      ),
    );
    bool written = false;
    bool claimed = false;
    try {
      await draft.create(exclusive: true);
      await write(draft);
      final int bytes = await draft.length();
      beforeCommit?.call();
      written = true;
      if (_overwrite) {
        await _check();
      } else {
        // 「先查再改名」之间有空档，独占建一个空文件占住这个名字才算数。
        try {
          await File(path).create(exclusive: true);
          claimed = true;
        } on PathExistsException {
          throw _occupied();
        }
      }
      await replaceFileAtomically(draft, File(path));
      claimed = false;
      return bytes;
    } on CtlFailure catch (e) {
      if (!written) rethrow;
      throw _keeping(draft, e);
    } on FileSystemException catch (e) {
      final CtlFailure failure = CtlFailure(
        422,
        'write_failed',
        '写不了 $path：${e.osError?.message ?? e.message}'
            '${e.path == null || e.path == path ? '' : '（${e.path}）'}',
      );
      throw written ? _keeping(draft, failure) : failure;
    } finally {
      if (claimed && await File(path).length() == 0) await File(path).delete();
      if (!written && await draft.exists()) await draft.delete();
    }
  }

  /// 换不上去但结果已经写好：同一个失败，带上结果留在哪。
  static CtlFailure _keeping(File draft, CtlFailure failure) => CtlFailure(
    failure.status,
    failure.code,
    '${failure.message ?? failure.code}（这次的结果留在 ${draft.path}）',
    <String, Object?>{...?failure.details, 'draft': draft.path},
  );

  static final Random _random = Random.secure();
}

/// 书库里登记着的、扩展名可能与导出产物相同的文件：有声书的音频与字幕、字幕书、视频。
Future<List<String>> ctlRegisteredLibraryFiles(
  FushiDatabase db,
) async => <String>[
  for (final Audiobook a in (await AudiobookRepository(
    db,
  ).buildBookKeyMap()).values) ...<String>[...?a.audioPaths, a.alignmentPath],
  for (final SrtBook s in await SrtBookRepository(db).listAll()) ...<String>[
    ...?s.audioPaths,
    s.srtPath,
  ],
  for (final VideoBookRow v in await VideoLibraryProjection.of(db).rows())
    // 多集视频的每一集都登记在播放列表里，videoPath 只是当前那一集。
    for (final String path in <String>[
      rootRegistry.localPathOrEmpty(v.videoPath),
      ...playlistEntryPaths(v.playlistJson),
    ])
      if (isLocalVideoFilePath(path)) path,
];
