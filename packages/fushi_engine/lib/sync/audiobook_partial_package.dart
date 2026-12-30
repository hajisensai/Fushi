/// 有声书增量包：收端已经有的文件不进包，只在清单里按内容（SHA-256 + 字节数）指明，安装时从
/// 收端自己那份里取（设计稿 docs/specs/2026-12-29-audiobook-partial-sync-design.md）。
///
/// 制作台做的有声书每章一个音频文件，补一章时其余章逐字节不变；整包重发等于每补一章就把
/// 整本书再传一遍。增量包与整包是**同一种包**（同一个 zip、同一份 manifest、同一次整套
/// 切换），只多一个 `reuse` 段：
///
/// ```json
/// "resources": {"<源路径>": "tts_s0001.m4a", …},
/// "reuse": {"tts_s0001.m4a": {"sha256": "…", "size": 7340032}}
/// ```
///
/// 按内容认、不按文件名或次序认，所以改名、重排的章也认得出。cue 与 manifest 的行始终整份
/// 发：时间轴只有一个真相源。
///
/// 本文件放 wire 类型、文件哈希与 host 侧「准备好的增量包」登记；打包 / 安装在
/// `SyncAssetPackageService`。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:fushi_compute/fushi_compute.dart' show ffcSha256FileSync;
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_core/sha256_digest.dart' show isSha256Hex;
import 'package:fushi_engine/sync/remote_json.dart' show remoteJsonParser;
import 'package:path/path.dart' as p;

/// `liveLibrary` 能力位：host 认得增量包，且有下面三个端点。
const String kAudiobookPartialPackageCapability = 'audiobookPartialPackage';

/// `POST /api/library/audiobooks/<身份>/resource-check`：推送方问「这些文件里你这本书已有
/// 哪些」，有的就不必传。请求体 `{files: [{sha256, size}]}`，应答 `{have: [{sha256, size}]}`。
const String kAudiobookResourceCheckSegment = 'resource-check';

/// `POST …/partial-package`：下载方报出自己已有的文件（请求体同上），应答 `{id}`；`id` 为
/// null = 一个都用不上，照常下整包。`GET …/partial-package/<id>` 下载那份包（续传、ETag、
/// `Repr-Digest` 与整包同一条路）。
const String kAudiobookPartialPackageSegment = 'partial-package';

/// 推来的增量包引用了 host 已经没有的文件：host 那份没动，推送方改发整包。
const int kAudiobookReuseMissingStatus = 424;

/// 一次最多报多少个文件（约二万章；一章两三个文件）。
const int kAudiobookPartialMaxFiles = 60000;

/// 文件清单请求体上限：每项约 90 字节。
const int kAudiobookPartialBodyMaxBytes = 8 * 1024 * 1024;

/// manifest 里列出「用收端自己那份」的文件的键。
const String kAudiobookPackageReuseKey = 'reuse';

/// 一个文件的内容身份。
final class AudiobookPackageFile {
  const AudiobookPackageFile({required this.sha256, required this.size});

  /// 对端 JSON 里的一项；形状不对抛 [FormatException]。
  @remoteJsonParser
  factory AudiobookPackageFile.fromJson(Object? json) {
    if (json is Map) {
      final Object? digest = json['sha256'];
      final Object? size = json['size'];
      if (digest is String && isSha256Hex(digest) && size is int && size >= 0) {
        return AudiobookPackageFile(sha256: digest, size: size);
      }
    }
    throw const FormatException('Invalid audiobook file entry');
  }

  /// 小写十六进制。
  final String sha256;
  final int size;

  Map<String, Object?> toJson() => <String, Object?>{
    'sha256': sha256,
    'size': size,
  };

  @override
  bool operator ==(Object other) =>
      other is AudiobookPackageFile &&
      other.sha256 == sha256 &&
      other.size == size;

  @override
  int get hashCode => Object.hash(sha256, size);
}

/// 请求 / 应答里的文件清单；不是列表、有坏项或超过 [kAudiobookPartialMaxFiles] 抛
/// [FormatException]。
@remoteJsonParser
Set<AudiobookPackageFile> parseAudiobookPackageFiles(Object? json) {
  if (json is! List || json.length > kAudiobookPartialMaxFiles) {
    throw const FormatException('Invalid audiobook file list');
  }
  return <AudiobookPackageFile>{
    for (final Object? file in json) AudiobookPackageFile.fromJson(file),
  };
}

/// [parseAudiobookPackageFiles] 的逆。
List<Object?> encodeAudiobookPackageFiles(
  Iterable<AudiobookPackageFile> files,
) => <Object?>[for (final AudiobookPackageFile f in files) f.toJson()];

/// host 端的**可选**能力（与 `AudiobookSubtitleHost` 同范式，不并进主接口）。没装 → 能力位
/// 是 false，client 照旧传整包。
abstract interface class AudiobookPartialPackageHost {
  /// [offered] 里，身份键为 [identity] 的这本书已有哪些。只看这一本登记的文件，不能拿来
  /// 探测 host 上别的东西。查无此书返回 null。
  Future<Set<AudiobookPackageFile>?> checkAudiobookFiles(
    String identity,
    Set<AudiobookPackageFile> offered,
  );

  /// 同 `exportAudiobook`，但内容在 [omit] 里的文件不进包、只在清单里指明。
  Future<File> exportAudiobookPartial(
    String identity, {
    required Set<AudiobookPackageFile> omit,
  });
}

// ── host：准备好的增量包 ─────────────────────────────────────────────────────

/// 一份准备好的增量包：哪本书、收端已有哪些文件。
typedef AudiobookPartialPlan = ({
  String identity,
  Set<AudiobookPackageFile> omit,
});

/// host 答应过的增量包（`POST …/partial-package` 发出的 id → 计划）。
///
/// 只记「省掉哪些内容」，不记包：下载 / 续传时按计划现打（经导出缓存），内容版本变了也照样
/// 对——省掉的文件按内容指明，收端有就是有。最多留 [maxPlans] 份，再多挤掉最久没用的；
/// 被挤掉的 id 回 404，client 改下整包。
class AudiobookPartialPlans {
  AudiobookPartialPlans({this.maxPlans = 16});

  final int maxPlans;

  final Map<String, AudiobookPartialPlan> _plans =
      <String, AudiobookPartialPlan>{};

  /// 登记一份计划，返回 id 与这次挤掉的旧 id（调用方据此清导出缓存）。同一本书、同一组文件
  /// 每次都是同一个 id，重复请求能接着上次的下载。
  ({String id, List<String> evicted}) register(
    String identity,
    Set<AudiobookPackageFile> omit,
  ) {
    final List<String> keys = <String>[
      for (final AudiobookPackageFile f in omit) '${f.sha256}:${f.size}',
    ]..sort();
    final String id = sha256
        .convert(utf8.encode('$identity\n${keys.join('\n')}'))
        .toString()
        .substring(0, 32);
    _plans
      ..remove(id)
      ..[id] = (identity: identity, omit: omit);
    final List<String> evicted = <String>[];
    while (_plans.length > maxPlans) {
      final String oldest = _plans.keys.first;
      _plans.remove(oldest);
      evicted.add(oldest);
    }
    return (id: id, evicted: evicted);
  }

  /// [identity] 这本书的计划 [id]；不认识、或是别的书的 id → null。
  AudiobookPartialPlan? of(String identity, String id) {
    final AudiobookPartialPlan? plan = _plans.remove(id);
    if (plan == null) return null;
    _plans[id] = plan;
    return plan.identity == identity ? plan : null;
  }
}

// ── 文件哈希 ────────────────────────────────────────────────────────────────

/// 有声书安装的版本目录名前缀：`<本书目录>/rev-<唯一后缀>/`。里面的文件由安装写下、之后不改。
const String kAudiobookVersionDirPrefix = 'rev-';

/// 版本目录里记着这一版各文件内容哈希的文件：算过一次就记下，重启之后不必把几个 GB 重读
/// 一遍。只在真的要比对时才写（从不更新的书不为它付代价），随目录一起回收。
const String kAudiobookDigestsFileName = '.fushi-digests.json';

typedef _Stat = ({int size, int modifiedMs});
typedef _Known = ({_Stat stat, String sha256});

/// 本进程算过的哈希：路径 → 当时的大小、修改时刻与哈希。大小或修改时刻变了就重算。
final Map<String, _Known> _known = <String, _Known>{};
const int _maxKnown = 2 * kAudiobookPartialMaxFiles;

/// 刚写完的文件不记：文件系统的修改时刻可能只精确到一两秒，这段时间里再改一次、大小又恰好
/// 相同，就看不出来。
const Duration _tooFresh = Duration(seconds: 3);

/// 一次只算一批：同时来的两个请求问的多半是同一本书，后一个直接用前一个的结果。
Future<void> _hashing = Future<void>.value();

/// 逐个文件算内容身份：文件路径 → 身份。不存在 / 读不了的不在结果里（调用方当成「没有这个
/// 文件」，照常传）。整文件读盘与哈希在后台 isolate 做。
Future<Map<String, AudiobookPackageFile>> digestAudiobookFiles(
  Iterable<String> paths,
) async {
  final List<String> wanted = <String>{
    for (final String path in paths)
      if (path.isNotEmpty) path,
  }.toList();
  final Future<void> previous = _hashing;
  final Completer<void> done = Completer<void>();
  _hashing = done.future;
  await previous;
  try {
    return await _digest(wanted);
  } finally {
    done.complete();
  }
}

Future<Map<String, AudiobookPackageFile>> _digest(List<String> paths) async {
  if (paths.isEmpty) return <String, AudiobookPackageFile>{};
  final Map<String, _Known> hints = <String, _Known>{
    for (final String path in paths) path: ?_known[path],
  };
  final Map<String, _Known> found = await runIsolateWithRoots(
    () => _digestSync(paths, hints),
    debugName: 'audiobook-digest',
  );
  if (_known.length + found.length > _maxKnown) _known.clear();
  for (final MapEntry<String, _Known> e in found.entries) {
    if (_settled(e.value.stat)) _known[e.key] = e.value;
  }
  return <String, AudiobookPackageFile>{
    for (final MapEntry<String, _Known> e in found.entries)
      e.key: AudiobookPackageFile(
        sha256: e.value.sha256,
        size: e.value.stat.size,
      ),
  };
}

bool _settled(_Stat stat) =>
    DateTime.now().millisecondsSinceEpoch - stat.modifiedMs >
    _tooFresh.inMilliseconds;

Map<String, _Known> _digestSync(List<String> paths, Map<String, _Known> hints) {
  final Map<String, _Known> found = <String, _Known>{};
  final Map<String, Map<String, _Known>> recorded =
      <String, Map<String, _Known>>{};
  final Set<String> learned = <String>{};
  for (final String path in paths) {
    try {
      final _Stat? stat = _statOf(path);
      if (stat == null) continue;
      final String dir = p.dirname(path);
      final Map<String, _Known> byName = recorded[dir] ??= _readRecorded(dir);
      final _Known? known = <_Known?>[
        hints[path],
        byName[p.basename(path)],
      ].where((_Known? k) => k != null && k.stat == stat).firstOrNull;
      final _Known now = known ?? (stat: stat, sha256: ffcSha256FileSync(path));
      found[path] = now;
      if (known == null && _settled(stat)) {
        byName[p.basename(path)] = now;
        learned.add(dir);
      }
    } on FileSystemException {
      // 读不了 = 当成没有，这个文件照常传。
    }
  }
  for (final String dir in learned) {
    if (p.basename(dir).startsWith(kAudiobookVersionDirPrefix)) {
      _writeRecorded(dir, recorded[dir]!);
    }
  }
  return found;
}

_Stat? _statOf(String path) {
  final FileStat stat = FileStat.statSync(path);
  if (stat.type != FileSystemEntityType.file) return null;
  return (size: stat.size, modifiedMs: stat.modified.millisecondsSinceEpoch);
}

/// 目录 [dir] 里 [kAudiobookDigestsFileName] 记着的哈希；没有 / 坏了 → 空（重算）。
Map<String, _Known> _readRecorded(String dir) {
  final File file = File(p.join(dir, kAudiobookDigestsFileName));
  if (!file.existsSync()) return <String, _Known>{};
  try {
    final Object? json = jsonDecode(file.readAsStringSync());
    if (json is! Map) return <String, _Known>{};
    final Map<String, _Known> out = <String, _Known>{};
    for (final MapEntry<Object?, Object?> e in json.entries) {
      final Object? name = e.key;
      final Object? value = e.value;
      if (name is! String || value is! Map) continue;
      final Object? modifiedMs = value['modifiedMs'];
      if (modifiedMs is! int) continue;
      final AudiobookPackageFile parsed = AudiobookPackageFile.fromJson(value);
      out[name] = (
        stat: (size: parsed.size, modifiedMs: modifiedMs),
        sha256: parsed.sha256,
      );
    }
    return out;
  } on FormatException {
    return <String, _Known>{};
  }
}

/// 记录只省时间：写不成（盘满、目录刚被回收）就不留，下次重算。
void _writeRecorded(String dir, Map<String, _Known> files) {
  final File file = File(p.join(dir, kAudiobookDigestsFileName));
  try {
    file.writeAsStringSync(
      jsonEncode(<String, Object?>{
        for (final MapEntry<String, _Known> e in files.entries)
          e.key: <String, Object?>{
            'sha256': e.value.sha256,
            'size': e.value.stat.size,
            'modifiedMs': e.value.stat.modifiedMs,
          },
      }),
    );
  } on FileSystemException {
    // 写了一半的读回来不是合法 JSON，[_readRecorded] 当成没有。
  }
}

/// 新版本目录 [dir] 沿用了这些已知内容的文件（文件名 → 身份）：把哈希一起带过去，下次更新
/// 只需读新来的那几章。
void carryAudiobookDigests(
  Directory dir,
  Map<String, AudiobookPackageFile> reused,
) {
  final Map<String, _Known> files = <String, _Known>{};
  for (final MapEntry<String, AudiobookPackageFile> e in reused.entries) {
    final _Stat? stat = _statOf(p.join(dir.path, e.key));
    if (stat != null) files[e.key] = (stat: stat, sha256: e.value.sha256);
  }
  _writeRecorded(dir.path, files);
}
